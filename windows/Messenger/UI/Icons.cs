using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Documents;
using Avalonia.Media;
using FluentIcons.Common;

namespace Messenger.UI;

/// The app's own icons, drawn to look like the Mac app's: the same shapes, a medium stroke of a tenth of the
/// icon's size, and solid shapes where the Mac app uses a ".fill" symbol. Each is designed on a 24-unit grid,
/// inked from about 2 to 22, so a 20 pt icon is as large as a Fluent one of the same size.
/// Keyed by the Fluent symbol the views already ask for; a symbol without a drawing falls back to Fluent.
public sealed class Icon : Control
{
    public static readonly StyledProperty<IBrush?> ForegroundProperty = TextElement.ForegroundProperty.AddOwner<Icon>();
    public IBrush? Foreground { get => GetValue(ForegroundProperty); set => SetValue(ForegroundProperty, value); }

    static Icon() => AffectsRender<Icon>(ForegroundProperty);

    readonly Geometry _geo;

    Icon(Geometry geo, double size) { _geo = geo; Width = Height = size; IsHitTestVisible = false; }

    public static Control Create(Symbol s, double size, IBrush? fg, bool filled)
    {
        if (Geo(s) is not { } g)
            return new FluentIcons.Avalonia.SymbolIcon { Symbol = s, FontSize = size, IconVariant = filled ? IconVariant.Filled : IconVariant.Regular, Foreground = fg ?? Th.PrimaryB, IsHitTestVisible = false };
        var i = new Icon(g, size);
        if (fg != null) i.Foreground = fg;
        return i;
    }

    public override void Render(DrawingContext ctx)
    {
        var k = Bounds.Width / 24;
        using (ctx.PushTransform(Matrix.CreateScale(k, k)))
            ctx.DrawGeometry(Foreground ?? Th.PrimaryB, null, _geo);
    }

    // MARK: drawing kit

    static readonly Dictionary<Symbol, Geometry?> Cache = new();

    public static Geometry? Geo(Symbol s)
    {
        lock (Cache)
        {
            if (Cache.TryGetValue(s, out var g)) return g;
            g = Build(s);
            if (g != null)
            {
                var b = g.Bounds;
                var k = Scale.GetValueOrDefault(s, 1);
                g = T(g, Matrix.CreateTranslation(-b.Center.X, -b.Center.Y) * Matrix.CreateScale(k, k) * Matrix.CreateTranslation(12, 12));
            }
            return Cache[s] = g;
        }
    }

    /// How much larger than drawn each icon shows, so that next to the others it has the size its Mac symbol
    /// has next to "circle" (measured from the Mac's symbols at 15 pt). Every icon is also centred on its ink.
    static readonly Dictionary<Symbol, double> Scale = new()
    {
        [Symbol.Add] = 1.04, [Symbol.Alert] = 1.20, [Symbol.AlertOff] = 1.14, [Symbol.AnimalCat] = 1.13, [Symbol.ArrowClockwise] = 1.09, [Symbol.ArrowExit] = 1.11, [Symbol.ArrowForward] = 1.09, [Symbol.ArrowReply] = 1.09, [Symbol.Attach] = 1.08, [Symbol.Camera] = 1.24, [Symbol.ChatMultiple] = 1.30, [Symbol.Checkmark] = 1.04, [Symbol.Color] = 1.24, [Symbol.Copy] = 1.27, [Symbol.Delete] = 1.23, [Symbol.Dismiss] = 1.16, [Symbol.Document] = 1.08, [Symbol.Edit] = 0.97, [Symbol.EyeOff] = 1.29, [Symbol.Flag] = 1.05, [Symbol.Food] = 1.14, [Symbol.HandRight] = 1.09, [Symbol.HandRightOff] = 1.10, [Symbol.Image] = 1.19, [Symbol.ImageCopy] = 1.27, [Symbol.ImageMultiple] = 1.23, [Symbol.Lightbulb] = 1.20, [Symbol.Link] = 1.09, [Symbol.Location] = 1.24, [Symbol.LockClosed] = 1.10, [Symbol.MailRead] = 1.23, [Symbol.MailUnread] = 1.30, [Symbol.Mic] = 1.06, [Symbol.MoreHorizontal] = 1.05, [Symbol.Open] = 1.05, [Symbol.Pause] = 1.16, [Symbol.People] = 1.18, [Symbol.Person] = 1.04, [Symbol.Play] = 1.09, [Symbol.Search] = 1.06, [Symbol.SignOut] = 1.11, [Symbol.TextBulletList] = 1.11, [Symbol.VehicleCar] = 1.25, [Symbol.Warning] = 0.96,
    };

    const double W = 2;  // the medium stroke

    static Geometry P(string d) => Geometry.Parse(d);
    /// a path stroked with round ends and joins
    static Geometry St(string d, double w = W) => P(d).GetWidenedGeometry(new Pen(Brushes.Black, w, lineCap: PenLineCap.Round, lineJoin: PenLineJoin.Round));
    static Geometry St(Geometry g, double w = W) => g.GetWidenedGeometry(new Pen(Brushes.Black, w, lineCap: PenLineCap.Round, lineJoin: PenLineJoin.Round));
    /// a closed path filled and stroked a little, which rounds its corners
    static Geometry Soft(string d, double round = 1.6) => U(P(d), St(d, round));
    static Geometry Ci(double x, double y, double r) => new EllipseGeometry(new Rect(x - r, y - r, 2 * r, 2 * r));
    static Geometry Ring(double x, double y, double r, double w = W) => St(Ci(x, y, r - 0), w);
    static Geometry RR(double x, double y, double w, double h, double r) => new RectangleGeometry(new Rect(x, y, w, h), r, r);
    static Geometry U(params Geometry[] g) => g.Aggregate((a, b) => new CombinedGeometry(GeometryCombineMode.Union, a, b));
    static Geometry X(Geometry a, params Geometry[] cut) => cut.Aggregate(a, (acc, c) => new CombinedGeometry(GeometryCombineMode.Exclude, acc, c));
    static Geometry T(Geometry g, Matrix m)
    {
        var copy = g.Clone();
        copy.Transform = new MatrixTransform(m);
        // flatten the transform into a combined geometry, so later unions and widenings see the moved shape
        return new CombinedGeometry(GeometryCombineMode.Union, copy, new RectangleGeometry(default));
    }
    static Geometry Mirror(Geometry g) => T(g, new Matrix(-1, 0, 0, 1, 24, 0));
    static Geometry Rotate(Geometry g, double deg) => T(g, Matrix.CreateTranslation(-12, -12) * Matrix.CreateRotation(deg * Math.PI / 180) * Matrix.CreateTranslation(12, 12));
    /// a solid shape crossed out like the Mac's ".slash" symbols: a gap cut along the diagonal, a thin bar inside it
    static Geometry Slashed(Geometry g) => U(X(g, St("M3.6 3.2 L20.8 20.4", 4.6)), St("M3.6 3.2 L20.8 20.4", 1.9));

    // MARK: shapes shared by several icons

    static Geometry Bell() => U(
        Soft("M12 3.2 C8.5 3.2 6.6 5.8 6.6 9.2 V12.8 L4.9 15.4 Q4.4 16.6 5.6 16.6 H18.4 Q19.6 16.6 19.1 15.4 L17.4 12.8 V9.2 C17.4 5.8 15.5 3.2 12 3.2 Z", 1),
        P("M9.6 18 H14.4 A2.4 2.4 0 0 1 9.6 18 Z"),
        Ci(12, 2.9, 1.1));

    static Geometry Hand()
    {
        Geometry Finger(double x, double top, double bottom, double w = 2.7) => RR(x, top, w, bottom - top, w / 2);
        return U(
            Finger(7.3, 4.4, 13.6), Finger(10.4, 2.4, 13), Finger(13.5, 3.4, 13), Finger(16.5, 6, 14.5, 2.5),
            Soft("M7.4 11.5 H19 V15.2 C19 19.2 16.2 21.6 12.6 21.6 C9.9 21.6 8.2 20.6 6.8 18.6 L3.7 13.9 Q3.1 12.7 4.2 12.1 Q5.2 11.6 6 12.5 L7.4 14.2 Z", 0.8));
    }

    static Geometry Envelope() => X(RR(2.2, 5.2, 19.6, 14, 2.4), St("M3 6.6 L12 13.4 L21 6.6", 1.5));

    static Geometry Person(double cx, double head, double headR, double top, double bottom, double half) => U(
        Ci(cx, head, headR),
        Soft($"M{F(cx - half)} {F(bottom)} C{F(cx - half + 0.4)} {F(top + 2.4)} {F(cx - half * 0.55)} {F(top)} {F(cx)} {F(top)} C{F(cx + half * 0.55)} {F(top)} {F(cx + half - 0.4)} {F(top + 2.4)} {F(cx + half)} {F(bottom)} Z", 1.2));

    static string F(double v) => v.ToString("0.##", System.Globalization.CultureInfo.InvariantCulture);

    static Geometry Photo(double x, double y, double w, double h) => U(
        St(RR(x, y, w, h, 2.6), 1.8),
        Soft($"M{F(x + 2.6)} {F(y + h - 2.4)} L{F(x + w * 0.38)} {F(y + h * 0.5)} L{F(x + w * 0.58)} {F(y + h * 0.72)} L{F(x + w * 0.7)} {F(y + h * 0.6)} L{F(x + w - 2.6)} {F(y + h - 2.4)} Z", 0.8),
        Ci(x + w * 0.72, y + h * 0.32, 1.5));

    static Geometry Doc(double x, double y, double w, double h) => U(
        P($"M{F(x + 2.2)} {F(y)} H{F(x + w - 5.6)} V{F(y + 4)} Q{F(x + w - 5.6)} {F(y + 5.6)} {F(x + w - 4)} {F(y + 5.6)} H{F(x + w)} V{F(y + h - 2.2)} Q{F(x + w)} {F(y + h)} {F(x + w - 2.2)} {F(y + h)} H{F(x + 2.2)} Q{F(x)} {F(y + h)} {F(x)} {F(y + h - 2.2)} V{F(y + 2.2)} Q{F(x)} {F(y)} {F(x + 2.2)} {F(y)} Z"),
        Soft($"M{F(x + w - 4.2)} {F(y + 0.2)} L{F(x + w - 0.2)} {F(y + 4.2)} H{F(x + w - 3.2)} Q{F(x + w - 4.2)} {F(y + 4.2)} {F(x + w - 4.2)} {F(y + 3.2)} Z", 0.6));

    static Geometry Speaker() => Soft("M2.8 9 H6.6 L12.2 4.4 V19.6 L6.6 15 H2.8 Z", 1);

    static Geometry Ellipsis3() => U(Ci(5, 12, 1.9), Ci(12, 12, 1.9), Ci(19, 12, 1.9));

    // MARK: the icons

    static Geometry? Build(Symbol s) => s switch
    {
        Symbol.Dismiss => St("M6.2 6.2 L17.8 17.8 M17.8 6.2 L6.2 17.8", 2.1),
        Symbol.Add => St("M12 4.6 V19.4 M4.6 12 H19.4", 2.1),
        Symbol.Checkmark => St("M5 12.6 L9.8 17.6 L19.2 6.2", 2.1),
        Symbol.ChevronLeft => St("M15 4.6 L7.6 12 L15 19.4", 2.2),
        Symbol.ChevronRight => St("M9 4.6 L16.4 12 L9 19.4", 2.2),
        Symbol.ChevronUp => St("M4.6 15.6 L12 8.2 L19.4 15.6", 2.2),
        Symbol.ChevronDown => St("M4.6 8.4 L12 15.8 L19.4 8.4", 2.2),
        Symbol.MoreHorizontal => Ellipsis3(),
        Symbol.Circle => Ring(12, 12, 9.2, 1.9),
        Symbol.Search => U(Ring(10.2, 10.2, 7, 2.1), St("M15.2 15.2 L20.6 20.6", 2.7)),
        Symbol.Info => U(Ring(12, 12, 9.2, 1.9), Ci(12, 7.6, 1.3), RR(9.2, 10.3, 3.6, 1.3, 0.3), RR(11.2, 10.3, 1.6, 6.9, 0.3), RR(9.1, 16, 5.8, 1.3, 0.3)),

        Symbol.DismissCircle => X(Ci(12, 12, 10), St("M8.6 8.6 L15.4 15.4 M15.4 8.6 L8.6 15.4", 2.2)),
        Symbol.CheckmarkCircle => X(Ci(12, 12, 10), St("M7.6 12.4 L10.8 15.6 L16.4 8.8", 2.2)),
        Symbol.ErrorCircle => X(Ci(12, 12, 10), St("M12 6.8 V12.8", 2.4), Ci(12, 16.8, 1.4)),
        Symbol.ArrowCircleDown => X(Ci(12, 12, 10), St("M12 6.6 V16.8 M7.9 12.8 L12 16.9 L16.1 12.8", 2.1)),
        Symbol.ArrowDownload => U(Ring(12, 12, 9.2, 1.9), St("M12 7 V16.4 M8.2 12.6 L12 16.4 L15.8 12.6", 1.9)),
        Symbol.PlayCircle => X(Ci(12, 12, 10), Soft("M10 8 L16.2 12 L10 16 Z", 1)),
        Symbol.Warning => X(Soft("M12 3.6 L21.4 19.8 H2.6 Z", 2.8), St("M12 9.4 V13.8", 2.3), Ci(12, 17, 1.3)),

        Symbol.Play => Soft("M7.4 4.8 L19 12 L7.4 19.2 Z", 2),
        Symbol.Pause => U(RR(5.8, 4.4, 4.2, 15.2, 1.3), RR(14, 4.4, 4.2, 15.2, 1.3)),
        // filled speakers, like SF's speaker.wave.2.fill / .1.fill / speaker.slash.fill
        Symbol.Speaker2 => U(Speaker(), St("M15.2 9.4 A3.8 3.8 0 0 1 15.2 14.6", 2), St("M17.9 6.6 A7.4 7.4 0 0 1 17.9 17.4", 2)),
        Symbol.Speaker1 => U(Speaker(), St("M15.2 9.4 A3.8 3.8 0 0 1 15.2 14.6", 2)),
        Symbol.SpeakerMute => U(Speaker(), St("M15.6 9.4 L20.6 14.6 M20.6 9.4 L15.6 14.6", 2)),
        Symbol.Mic => U(RR(8.4, 2.4, 7.2, 12.2, 3.6), St("M5.4 11 A6.6 6.6 0 0 0 18.6 11 M12 17.6 V21.2", 1.9)),
        Symbol.Camera => U(X(U(RR(2.2, 6.4, 19.6, 14, 3), Soft("M8.4 6.6 L9.6 4.5 Q10 3.8 10.8 3.8 H13.2 Q14 3.8 14.4 4.5 L15.6 6.6 Z", 0.8)), Ci(12, 13.3, 4.8)), Ci(12, 13.3, 3.2)),
        Symbol.Image => Photo(2.4, 4.4, 19.2, 15.2),
        Symbol.ImageMultiple => U(X(St(RR(6.4, 2.6, 15.4, 12, 2.4), 1.8), RR(1.4, 5.6, 18, 16.4, 3.4)), Photo(2.4, 6.6, 15.6, 13.4)),
        Symbol.Document => Doc(4.4, 2.2, 15.2, 19.6),
        Symbol.Copy or Symbol.ImageCopy => U(X(St(RR(8.6, 2.4, 11.8, 14.6, 2.4), 1.8), RR(2.6, 5.6, 14.8, 17.4, 3.2)), St(RR(3.6, 6.6, 11.8, 14.8, 2.4), 1.8)),
        Symbol.Attach => St("M15.6 7.2 L8.6 14.2 A2.1 2.1 0 0 0 11.6 17.2 L18.4 10.4 A4 4 0 0 0 12.7 4.7 L5.7 11.7 A5.8 5.8 0 0 0 13.9 19.9 L20 13.8", 1.8),
        Symbol.Link => Link(),
        Symbol.Open => U(St(RR(3.6, 3.6, 16.8, 16.8, 3.6), 1.9), St("M9.2 14.8 L15.2 8.8 M10.4 8.8 H15.2 V13.6", 1.9)),
        Symbol.ArrowClockwise => U(St("M19 12.6 A7.2 7.2 0 1 1 12 5.4 H14", 2), St("M12.4 2.2 L15.4 5.4 L12.4 8.6", 2)),
        Symbol.TextBulletList => U(Ci(4.6, 6, 1.5), Ci(4.6, 12, 1.5), Ci(4.6, 18, 1.5), St("M9.4 6 H20.2 M9.4 12 H20.2 M9.4 18 H20.2", 1.9)),

        Symbol.Delete => U(
            St("M4 6 H20", 2.1),
            St("M9.4 5.4 V4.6 Q9.4 3.2 10.8 3.2 H13.2 Q14.6 3.2 14.6 4.6 V5.4", 1.8),
            X(Soft("M5.8 8.2 H18.2 L17.3 19.6 Q17.2 21 15.8 21 H8.2 Q6.8 21 6.7 19.6 Z", 0.6), St("M9.7 10.8 L10 18.2 M12 10.8 V18.2 M14.3 10.8 L14 18.2", 1.1))),
        Symbol.Edit => X(Soft("M16.4 4.2 L19.8 7.6 L8.6 18.8 L4.2 19.8 L5.2 15.4 Z", 0.8), St("M14.6 6.2 L17.8 9.4", 0.9)),
        Symbol.Alert => Bell(),
        Symbol.AlertOff => Slashed(Bell()),
        Symbol.LockClosed => U(RR(5, 10.4, 14, 11, 2.4), St("M8.1 10.6 V7.6 A3.9 3.9 0 0 1 15.9 7.6 V10.6", 2.2)),
        Symbol.ShieldLock => U(St("M12 2.8 L19.4 5.6 V11.4 C19.4 16.2 16.3 19.6 12 21.2 C7.7 19.6 4.6 16.2 4.6 11.4 V5.6 Z", 1.9),
            RR(8.9, 11, 6.2, 5.2, 1.1), St("M10.3 11.2 V9.8 A1.7 1.7 0 0 1 13.7 9.8 V11.2", 1.4)),
        Symbol.MailUnread => U(X(Envelope(), Ci(19.6, 5.4, 4.6)), Ci(19.6, 5.4, 3)),
        Symbol.MailRead => X(Soft("M2.6 10.2 L12 3.4 L21.4 10.2 V18.8 Q21.4 20.8 19.4 20.8 H4.6 Q2.6 20.8 2.6 18.8 Z", 0.8), St("M3.4 11 L12 16.6 L20.6 11", 1.4), St("M3.4 20.2 L9.6 15 M20.6 20.2 L14.4 15", 1.2)),
        Symbol.HandRight => Hand(),
        Symbol.HandRightOff => Slashed(Hand()),
        Symbol.Person => Person(12, 7.4, 4.4, 13.6, 21, 8.2),
        Symbol.People => People(),
        Symbol.Color => X(Soft("M12 3 C6.6 3 2.6 6.8 2.6 11.6 C2.6 16.6 6.6 20.6 11 20.6 C12.8 20.6 13.6 19.6 13.3 18.2 C13 16.8 13.6 15.6 15.3 15.6 H17.4 C19.8 15.6 21.4 13.8 21.4 11.2 C21.4 6.6 17.3 3 12 3 Z", 0.6),
            Ci(7.2, 11.4, 1.7), Ci(9.2, 7.2, 1.7), Ci(13.9, 6.4, 1.7), Ci(17.6, 9.2, 1.7), Ci(9.4, 16, 2.1)),
        Symbol.Globe => U(Ring(12, 12, 9.2, 1.9), X(Soft("M16 8 L13.4 13.4 L8 16 L10.6 10.6 Z", 0.6), Ci(12, 12, 1.1))),
        Symbol.EyeOff => Slashed(U(St("M2.4 12 C5 7.4 8.3 5.4 12 5.4 C15.7 5.4 19 7.4 21.6 12 C19 16.6 15.7 18.6 12 18.6 C8.3 18.6 5 16.6 2.4 12 Z", 1.8), Ci(12, 12, 3.4))),
        Symbol.ArrowExit or Symbol.SignOut => U(
            St("M13.6 5 V4.4 Q13.6 2.6 11.8 2.6 H6.2 Q4.2 2.6 4.2 4.6 V19.4 Q4.2 21.4 6.2 21.4 H11.8 Q13.6 21.4 13.6 19.6 V19", 1.9),
            St("M9.6 12 H21 M17.4 8.4 L21 12 L17.4 15.6", 1.9)),
        Symbol.ArrowReply => Reply(),
        Symbol.ArrowForward => Mirror(Reply()),
        Symbol.Location => U(Ci(12, 6.6, 3.8), St("M12 10 V16.6", 2), X(St(new EllipseGeometry(new Rect(3.6, 14.2, 16.8, 6.4)), 1.6), RR(10.2, 13.6, 3.6, 4.4, 1))),
        Symbol.ChatMultiple => U(
            X(St("M4.4 3.6 H13.6 Q15.6 3.6 15.6 5.6 V10.4 Q15.6 12.4 13.6 12.4 H8.6 L5.4 15.2 V12.4 H4.4 Q2.4 12.4 2.4 10.4 V5.6 Q2.4 3.6 4.4 3.6 Z", 1.7), RR(7.4, 7.4, 15.6, 13.2, 3)),
            St("M19.6 8.4 H10.4 Q8.4 8.4 8.4 10.4 V15.2 Q8.4 17.2 10.4 17.2 H15.4 L18.6 20 V17.2 H19.6 Q21.6 17.2 21.6 15.2 V10.4 Q21.6 8.4 19.6 8.4 Z", 1.7)),

        // emoji picker sections (outline, like the Mac picker's)
        Symbol.Emoji => U(Ring(12, 12, 9.2, 1.9), RR(8.4, 8, 2, 3.4, 1), RR(13.6, 8, 2, 3.4, 1), St("M8.2 14.2 Q12 17.8 15.8 14.2", 1.9)),
        Symbol.HandWave => U(Rotate(Hand(), -24), St("M3.4 6.2 Q3.4 3.8 5.4 2.6", 1.5), St("M18.6 21.4 Q20.6 20.2 20.6 17.8", 1.5)),
        Symbol.AnimalCat => U(St("M5.2 18.8 C4.6 10 10.2 4.6 20.2 4.4 C20.4 14.4 15 19.6 6.4 19 Z", 1.9), St("M3.6 20.6 L13.6 10.6", 1.9)),
        Symbol.Food => U(St("M5.6 3 V8.6 M8.4 3 V21 M11.2 3 V8.6 M5.6 8.6 Q5.6 11.4 8.4 11.4 Q11.2 11.4 11.2 8.6", 1.8), Soft("M18.4 3 C16 4.6 15 8.6 15.4 13.2 H18.4 Z", 0.8), St("M17.2 13 V21", 2.4)),
        Symbol.VehicleCar => U(St("M5.2 11 L6.5 6.9 Q7.1 5 9 5 H15 Q16.9 5 17.5 6.9 L18.8 11", 1.8), St(RR(3, 11, 18, 6.6, 2.4), 1.8), RR(4.6, 17, 3.2, 3.2, 1), RR(16.2, 17, 3.2, 3.2, 1), Ci(6.8, 14.3, 1.1), Ci(17.2, 14.3, 1.1), St("M10 14.3 H14", 1.4)),
        Symbol.SportSoccer => U(Ring(12, 12, 9.2, 1.8), Soft("M12 8.6 L15.3 11 L14 14.8 H10 L8.7 11 Z", 0.6), St("M12 8.6 V3.2 M15.3 11 L20.4 9.4 M14 14.8 L17.1 19.4 M10 14.8 L6.9 19.4 M8.7 11 L3.6 9.4", 1.3)),
        Symbol.Lightbulb => U(St("M9 16.4 C9 14 6 12.6 6 9 A6 6 0 0 1 18 9 C18 12.6 15 14 15 16.4 Z", 1.8), St("M9.3 19 H14.7 M10.4 21.5 H13.6", 1.8)),
        Symbol.Heart => St("M12 20 C12 20 3 14.6 3 8.8 C3 5.8 5.2 3.8 7.8 3.8 C9.7 3.8 11.2 4.9 12 6.6 C12.8 4.9 14.3 3.8 16.2 3.8 C18.8 3.8 21 5.8 21 8.8 C21 14.6 12 20 12 20 Z", 1.9),
        Symbol.Flag => St("M5 21.4 V3.6 M5 4.6 C8 3 10.5 3.6 12.5 4.6 C14.6 5.6 17 6.2 20 4.8 V13.6 C17 15 14.6 14.4 12.5 13.4 C10.5 12.4 8 11.8 5 13.3", 1.9),
        Symbol.Clock => U(Ring(12, 12, 9.2, 1.9), St("M12 6.6 V12 H16.2", 1.9)),
        _ => null,
    };

    static Geometry Reply() => Soft("M10.2 4.4 L2.8 11.2 L10.2 18 V13.8 C14.6 13.6 17.8 15.2 20.8 19.6 C20.2 13.2 16.6 8.8 10.2 8.5 Z", 1.6);

    static Geometry People()
    {
        var front = Person(16.2, 7.8, 3.7, 13.4, 20.2, 7);
        var back = Person(7.6, 8.6, 3.3, 14.2, 19.8, 6.2);
        return U(X(back, St(front, 2.8), front), front);
    }

    static Geometry Link()
    {
        // two chain links on the diagonal, the lower one cut where the upper one passes over it
        Geometry Outer(string d) => St(d, 7.6);
        Geometry Inner(string d) => St(d, 3.8);
        const string a = "M5.6 18.4 L10 14", b = "M14 10 L18.4 5.6";
        var linkA = X(Outer(a), Inner(a));
        var linkB = X(Outer(b), Inner(b));
        return U(X(linkA, St(b, 10.4)), linkB, St("M9.8 14.2 L14.2 9.8", 1.9));
    }
}
