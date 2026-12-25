package main

import (
	"context"
	"crypto/subtle"
	"errors"
	"flag"
	"fmt"
	"net"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"syscall"
	"time"

	"github.com/rs/zerolog"
	zlog "github.com/rs/zerolog/log"
	"go.mau.fi/util/dbutil"
	_ "go.mau.fi/util/dbutil/litestream"
	"gopkg.in/yaml.v3"
	"maunium.net/go/mautrix/bridgev2"
	"maunium.net/go/mautrix/bridgev2/bridgeconfig"
	"maunium.net/go/mautrix/bridgev2/commands"
	"maunium.net/go/mautrix/bridgev2/database"
	"maunium.net/go/mautrix/bridgev2/networkid"

	"go.mau.fi/mautrix-meta/pkg/connector"
	"go.mau.fi/mautrix-meta/pkg/metaid"
	"go.mau.fi/mautrix-meta/pkg/msgconv"
)

type Engine struct {
	br    *bridgev2.Bridge
	lm    *LocalMatrix
	conn  *connector.MetaConnector
	store *Store
	log   zerolog.Logger
	token string

	themeFetch sync.Mutex
	assets     sync.Map
	loginLock  sync.Mutex
	loginProc  bridgev2.LoginProcess
}

func main() {
	dataDir := flag.String("data", "", "data directory")
	debug := flag.Bool("debug", false, "verbose logging")
	listen := flag.String("listen", "127.0.0.1:0", "listen address")
	flag.Parse()
	if runtime.GOOS == "darwin" {
		// apps started from Finder get a bare PATH; Homebrew's ffmpeg, if there, converts voice clips
		os.Setenv("PATH", os.Getenv("PATH")+":/opt/homebrew/bin:/usr/local/bin")
	}
	if *dataDir == "" {
		home, _ := os.UserHomeDir()
		*dataDir = filepath.Join(home, "Library", "Application Support", "local.messenger.native")
	}
	if err := os.MkdirAll(*dataDir, 0o700); err != nil {
		fmt.Fprintln(os.Stderr, "mkdir:", err)
		os.Exit(1)
	}
	token := os.Getenv("MX_ENGINE_TOKEN")
	if token == "" {
		fmt.Fprintln(os.Stderr, "MX_ENGINE_TOKEN not set")
		os.Exit(1)
	}

	level := zerolog.InfoLevel
	if *debug {
		level = zerolog.DebugLevel
	}
	logFile, err := os.OpenFile(filepath.Join(*dataDir, "engine.log"), os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o600)
	if err != nil {
		fmt.Fprintln(os.Stderr, "log:", err)
		os.Exit(1)
	}
	log := zerolog.New(zerolog.MultiLevelWriter(logFile, zerolog.ConsoleWriter{Out: os.Stderr, TimeFormat: "15:04:05"})).
		Level(level).With().Timestamp().Logger()
	// messagix reports Messenger data it can't parse (e.g. unknown table names) through zerolog's
	// global logger; send that to our log too instead of an unread stderr
	zlog.Logger = log.With().Str("component", "messagix-global").Logger()

	e, err := newEngine(*dataDir, token, log)
	if err != nil {
		log.Fatal().Err(err).Msg("Failed to initialize engine")
	}

	ln, err := net.Listen("tcp", *listen)
	if err != nil {
		log.Fatal().Err(err).Msg("Failed to listen")
	}
	srv := &http.Server{Handler: e.router(), ReadHeaderTimeout: 10 * time.Second}
	go func() {
		if err := srv.Serve(ln); err != nil && !errors.Is(err, http.ErrServerClosed) {
			log.Fatal().Err(err).Msg("HTTP server failed")
		}
	}()
	// The Swift app reads this line to find the API port.
	fmt.Printf("READY %d\n", ln.Addr().(*net.TCPAddr).Port)

	ctx := context.Background()
	if err = e.start(ctx); err != nil {
		log.Fatal().Err(err).Msg("Failed to start bridge")
	}

	// Exit when the parent app goes away (stdin closes) or on signal.
	stop := make(chan os.Signal, 1)
	signal.Notify(stop, syscall.SIGINT, syscall.SIGTERM)
	go func() {
		buf := make([]byte, 64)
		for {
			if _, err := os.Stdin.Read(buf); err != nil {
				stop <- syscall.SIGTERM
				return
			}
		}
	}()
	<-stop
	log.Info().Msg("Shutting down")
	_ = srv.Close()
	e.br.StopWithTimeout(5 * time.Second)
}

func newEngine(dataDir, token string, log zerolog.Logger) (*Engine, error) {
	db, err := dbutil.NewFromConfig("messenger-native", dbutil.Config{
		PoolConfig: dbutil.PoolConfig{
			Type:         "sqlite3-fk-wal",
			URI:          "file:" + filepath.ToSlash(filepath.Join(dataDir, "messenger.db")) + "?_txlock=immediate",
			MaxOpenConns: 5,
			MaxIdleConns: 1,
		},
	}, dbutil.ZeroLogger(log.With().Str("db_section", "main").Logger()))
	if err != nil {
		return nil, fmt.Errorf("open db: %w", err)
	}

	store := &Store{db: db}
	hub := NewHub()
	lm := &LocalMatrix{store: store, mediaDir: filepath.Join(dataDir, "media"), hub: hub, log: log.With().Str("component", "local").Logger()}

	conn := &connector.MetaConnector{}
	example, cfgPtr, _ := conn.GetConfig()
	if err = yaml.Unmarshal([]byte(example), cfgPtr); err != nil {
		return nil, fmt.Errorf("parse connector config: %w", err)
	}
	msgconv.KeepOriginalVoiceFormat = true
	msgconv.AdminMessageText = adminMessageText
	msgconv.ViewOnceActionText = viewOnceActionText
	conn.Config.CacheConnectionState = true
	conn.Config.E2EEBackfill = true
	conn.Config.MarketplaceSpace = false
	conn.Config.ThreadBackfill.BatchCount = 3
	conn.Config.ThreadBackfill.BatchDelay = 2 * time.Second

	bcfg := &bridgeconfig.BridgeConfig{
		CommandPrefix:                 "\x00mx-cmd",
		PrivateChatPortalMeta:         true,
		AsyncEvents:                   false,
		SplitPortals:                  false,
		BridgeStatusNotices:           "none",
		TransientStateDebounce:        5 * time.Second,
		UnknownErrorAutoReconnect:     1 * time.Minute,
		UnknownErrorMaxAutoReconnects: 30,
		DeduplicateMatrixMessages:     true,
		PortalEventBuffer:             64,
		CrossRoomReplies:              false,
		ViewLimitedMedia:              true,
		Permissions: bridgeconfig.PermissionConfig{
			string(meMXID): &bridgeconfig.Permissions{SendEvents: true, Login: true, DoublePuppet: true, Admin: true, MaxLogins: 1},
		},
		Backfill: bridgeconfig.BackfillConfig{
			Enabled:              true,
			MaxInitialMessages:   50,
			MaxCatchupMessages:   500,
			UnreadHoursThreshold: 168,
			Queue: bridgeconfig.BackfillQueueConfig{
				Enabled:    false,
				Manual:     true,
				BatchSize:  100,
				BatchDelay: 1,
				MaxBatches: -1,
			},
		},
	}

	br := bridgev2.NewBridge("", db, log, bcfg, lm, conn, commands.NewProcessor)
	return &Engine{br: br, lm: lm, conn: conn, store: store, log: log, token: token}, nil
}

func (e *Engine) start(ctx context.Context) error {
	connector.TableHook = e.onTable
	if err := e.store.Init(ctx); err == nil {
		_ = e.store.InitThreads(ctx)
		if e.store.KVGet(ctx, "thread_props_synced") != "2" {
			// one full sync so we learn themes/emoji/nicknames/sync groups of existing chats
			e.conn.Config.CacheConnectionState = false
		}
	}
	// br.Start in steps, so chats can be put right before Messenger connects
	ctx = e.br.Log.WithContext(ctx)
	if err := e.br.StartConnectors(ctx); err != nil {
		return err
	}
	if n, err := e.dropLostPortals(ctx); err != nil {
		e.log.Err(err).Msg("Failed to look for chats without a local copy")
	} else if n > 0 {
		e.log.Info().Int("chats", n).Msg("Chats without a local copy will be fetched again")
		e.conn.Config.CacheConnectionState = false
		if err = e.resetThreadBackfill(ctx); err != nil {
			e.log.Err(err).Msg("Failed to restart fetching of chats")
		}
	}
	if n, err := e.restoreProfiles(ctx); err != nil {
		e.log.Err(err).Msg("Failed to restore names and avatars")
	} else if n > 0 {
		e.log.Info().Int("people", n).Msg("Restored names and avatars")
	}
	if err := e.br.StartLogins(ctx); err != nil {
		return err
	}
	go e.br.PostStart(ctx)
	go func() {
		e.repairPlaceholders(e.br.BackgroundCtx)
		e.markViewOnce(e.br.BackgroundCtx)
	}()
	user, err := e.br.GetUserByMXID(ctx, meMXID)
	if err != nil {
		return err
	}
	if user.AccessToken == "" {
		if err = user.LoginDoublePuppet(ctx, "local"); err != nil {
			e.log.Warn().Err(err).Msg("Failed to set up double puppet")
		}
	}
	return nil
}

// dropLostPortals forgets chats the bridge believes exist here though their local copy is gone, as logging
// out used to leave them: their messages went nowhere and the chats never showed up again. Once forgotten,
// they are set up afresh when Messenger next lists them.
func (e *Engine) dropLostPortals(ctx context.Context) (int, error) {
	portals, err := e.br.GetAllPortalsWithMXID(ctx)
	if err != nil {
		return 0, err
	}
	n := 0
	for _, p := range portals {
		// spaces never have a local copy (see CreateRoom)
		if p.RoomType == database.RoomTypeSpace || strings.HasPrefix(string(p.MXID), "!space-") || e.store.RoomExists(ctx, p.MXID) {
			continue
		}
		if err = e.dropPortal(ctx, p); err != nil {
			return n, err
		}
		n++
	}
	return n, nil
}

// dropPortal removes a chat from this computer only; nothing changes on Messenger.
func (e *Engine) dropPortal(ctx context.Context, p *bridgev2.Portal) error {
	roomID := p.MXID
	if err := p.Delete(ctx); err != nil {
		return err
	}
	return e.store.DeleteRoom(ctx, roomID)
}

// resetThreadBackfill makes the next connection go through the older chats again.
func (e *Engine) resetThreadBackfill(ctx context.Context) error {
	user, err := e.user(ctx)
	if err != nil {
		return err
	}
	for _, ul := range user.GetUserLogins() {
		meta, ok := ul.Metadata.(*metaid.UserLoginMetadata)
		if !ok {
			continue
		}
		meta.BackfillCompleted, meta.E2EEBackfillCompleted, meta.ThreadBackfillCursor = false, false, ""
		if err = ul.Save(ctx); err != nil {
			return err
		}
	}
	return nil
}

func (e *Engine) user(ctx context.Context) (*bridgev2.User, error) {
	return e.br.GetUserByMXID(ctx, meMXID)
}

func (e *Engine) login(ctx context.Context) *bridgev2.UserLogin {
	u, err := e.user(ctx)
	if err != nil || u == nil {
		return nil
	}
	return u.GetDefaultLogin()
}

func (e *Engine) checkToken(r *http.Request) bool {
	t := r.Header.Get("Authorization")
	if len(t) > 7 && t[:7] == "Bearer " {
		t = t[7:]
	} else {
		t = r.URL.Query().Get("token")
	}
	return subtle.ConstantTimeCompare([]byte(t), []byte(e.token)) == 1
}

func nidUser(s string) networkid.UserID { return networkid.UserID(s) }
