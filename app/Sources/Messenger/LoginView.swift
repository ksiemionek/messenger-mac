import SwiftUI
import WebKit

/// Embedded Facebook login page. Once Facebook sets the session cookies we hand them
/// to the engine — the password itself never leaves Facebook's page.
struct LoginWebView: NSViewRepresentable {
    let userAgent: String
    let onCookies: ([String: String]) -> Void

    static func clearWebsiteData() async {
        let store = WKWebsiteDataStore.default()
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        let records = await store.dataRecords(ofTypes: types)
        await store.removeData(ofTypes: types, for: records)
    }

    func makeCoordinator() -> Coordinator { Coordinator(onCookies: onCookies) }

    func makeNSView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()
        let web = WKWebView(frame: .zero, configuration: cfg)
        web.customUserAgent = userAgent
        web.navigationDelegate = context.coordinator
        context.coordinator.web = web
        web.load(URLRequest(url: URL(string: "https://www.facebook.com/login/")!))
        context.coordinator.startPolling()
        return web
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}

    static func dismantleNSView(_ nsView: WKWebView, coordinator: Coordinator) {
        coordinator.stop()
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        let onCookies: ([String: String]) -> Void
        weak var web: WKWebView?
        private var timer: Timer?
        private var delivered = false

        init(onCookies: @escaping ([String: String]) -> Void) { self.onCookies = onCookies }

        func startPolling() {
            timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.checkCookies() }
            }
        }

        func stop() { timer?.invalidate(); timer = nil }

        nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            MainActor.assumeIsolated { self.checkCookies() }
        }

        func checkCookies() {
            guard !delivered, let web else { return }
            web.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
                MainActor.assumeIsolated {
                    var map: [String: String] = [:]
                    for c in cookies where c.domain.hasSuffix("facebook.com") {
                        map[c.name] = c.value
                    }
                    // c_user + xs means the login finished (incl. 2FA/checkpoints)
                    guard !self.delivered, map["c_user"] != nil, map["xs"] != nil, map["datr"] != nil else { return }
                    // make sure we're past checkpoint pages
                    if let path = web.url?.path, path.hasPrefix("/checkpoint") || path.hasPrefix("/two_step") || path.hasPrefix("/login") {
                        return
                    }
                    self.delivered = true
                    self.stop()
                    self.onCookies(map)
                }
            }
        }
    }
}

struct LoginView: View {
    @Environment(AppModel.self) private var app
    @State private var showWeb = false

    var body: some View {
        VStack(spacing: 0) {
            if showWeb, let ua = app.status?.userAgent {
                ZStack {
                    LoginWebView(userAgent: ua) { cookies in
                        Task { await app.submitCookies(cookies) }
                    }
                    if app.loginBusy {
                        Color.black.opacity(0.35)
                        VStack(spacing: 12) {
                            ProgressView().controlSize(.large)
                            Text("Łączenie z Messengerem…").foregroundStyle(.white).font(.headline)
                        }
                    }
                }
                if let err = app.loginError {
                    HStack {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text(err).font(.callout)
                        Spacer()
                        Button("Spróbuj ponownie") {
                            app.loginError = nil
                            showWeb = false
                            Task {
                                await LoginWebView.clearWebsiteData()
                                showWeb = true
                            }
                        }
                    }
                    .padding(10)
                    .background(.bar)
                }
            } else {
                welcome
            }
        }
    }

    private var welcome: some View {
        VStack(spacing: 22) {
            Spacer()
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().frame(width: 120, height: 120)
            Text("Messenger").font(.system(size: 34, weight: .bold))
            if app.sessionExpired {
                Label("Facebook zakończył sesję tej aplikacji, np. po wylogowaniu jej na innym urządzeniu. Zaloguj się ponownie – czaty zostaną na miejscu.", systemImage: "exclamationmark.triangle.fill")
                    .multilineTextAlignment(.center)
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.12)))
                    .frame(maxWidth: 440)
            }
            Text("Zaloguj się kontem Facebooka. Hasło wpisujesz bezpośrednio na stronie Facebooka – aplikacja zapisuje tylko sesję, lokalnie na tym Macu.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 420)
            Button {
                showWeb = true
            } label: {
                Text(app.sessionExpired ? "Zaloguj się ponownie" : "Zaloguj się przez Facebooka")
                    .font(.headline)
                    .padding(.horizontal, 28).padding(.vertical, 10)
                    .background(Capsule().fill(OutgoingGradient()))
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            Spacer()
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
