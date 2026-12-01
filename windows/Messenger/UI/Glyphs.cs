using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Media;
using Avalonia.Threading;

namespace Messenger.UI;

public enum GlyphKind { Plus, Camera, Photo, Mic, Send, Compose, Smiley, Search, Info }

/// Messenger's own composer icons, drawn as single filled shapes so a theme gradient paints them in one piece.
/// Ported from the Mac app's ComposerIcons (measured on a screenshot of Messenger's composer).
public sealed class Glyph : Control
{
    readonly GlyphKind _kind;
    IBrush? _fill;
    public IBrush? Fill { get => _fill; set { _fill = value; InvalidateVisual(); } }

    public Glyph(GlyphKind kind, double w, double h, IBrush? fill = null)
    {
        _kind = kind; Width = w; Height = h; _fill = fill; IsHitTestVisible = false;
    }

    sealed class G(Rect r, double w, double h)
    {
        public Point P(double x, double y) => new(r.X + x * r.Width / w, r.Y + y * r.Height / h);
        public double Len(double v) => v * r.Height / h;
        public Rect R(double x, double y, double rw, double rh) => new(P(x, y), new Size(rw * r.Width / w, rh * r.Height / h));
        public Geometry Circle(double x, double y, double radius) => new EllipseGeometry(new Rect(P(x, y).X - Len(radius), P(x, y).Y - Len(radius), Len(radius) * 2, Len(radius) * 2));
    }

    static Geometry Sub(Geometry a, Geometry b) => new CombinedGeometry(GeometryCombineMode.Exclude, a, b);
    static Geometry Add(Geometry a, Geometry b) => new CombinedGeometry(GeometryCombineMode.Union, a, b);
    static Geometry And(Geometry a, Geometry b) => new CombinedGeometry(GeometryCombineMode.Intersect, a, b);
    static Geometry Stroke(Geometry g, double w, PenLineCap cap = PenLineCap.Round) =>
        g.GetWidenedGeometry(new Pen(Brushes.Black, w, lineCap: cap, lineJoin: PenLineJoin.Round));

    /// CoreGraphics' addArc(tangent1End:tangent2End:radius:): a line to where the corner's arc starts, then the arc
    public static void TangentArc(StreamGeometryContext c, ref Point cur, Point t1, Point t2, double r)
    {
        var u1 = Norm(cur - t1); var u2 = Norm(t2 - t1);
        var cos = u1.X * u2.X + u1.Y * u2.Y;
        var theta = Math.Acos(Math.Clamp(cos, -1, 1));
        if (r <= 0 || theta < 1e-4 || Math.PI - theta < 1e-4) { c.LineTo(t1); cur = t1; return; }
        var d = r / Math.Tan(theta / 2);
        var a = t1 + u1 * d; var b = t1 + u2 * d;
        var turn = -u1.X * u2.Y + u1.Y * u2.X;
        c.LineTo(a);
        c.ArcTo(b, new Size(r, r), 0, false, turn > 0 ? SweepDirection.Clockwise : SweepDirection.CounterClockwise);
        cur = b;
    }

    static Vector Norm(Vector v) { var l = Math.Sqrt(v.X * v.X + v.Y * v.Y); return l == 0 ? v : v / l; }

    static Geometry RoundRect(Rect r, double radius) => new RectangleGeometry(r, radius, radius);

    public static Geometry Build(GlyphKind kind, Rect r)
    {
        switch (kind)
        {
            case GlyphKind.Plus:
            {
                var g = new G(r, 89, 89);
                var cross = new StreamGeometry();
                using (var c = cross.Open())
                {
                    c.BeginFigure(g.P(25, 44.5), false); c.LineTo(g.P(64, 44.5)); c.EndFigure(false);
                    c.BeginFigure(g.P(44.5, 25), false); c.LineTo(g.P(44.5, 64)); c.EndFigure(false);
                }
                return Sub(g.Circle(44.5, 44.5, 44.5), Stroke(cross, g.Len(9)));
            }
            case GlyphKind.Camera:
            {
                var g = new G(r, 98, 82);
                const double top = 12.5;
                var body = RoundRect(g.R(0, top, 98, 82 - top), g.Len(17));
                var bump = new StreamGeometry();
                using (var c = bump.Open())
                {
                    var cur = g.P(18, top);
                    c.BeginFigure(cur, true);
                    TangentArc(c, ref cur, g.P(24.5, top), g.P(36, 0), g.Len(5));
                    TangentArc(c, ref cur, g.P(36, 0), g.P(62, 0), g.Len(8));
                    TangentArc(c, ref cur, g.P(62, 0), g.P(73.5, top), g.Len(8));
                    TangentArc(c, ref cur, g.P(73.5, top), g.P(80, top), g.Len(5));
                    c.LineTo(g.P(80, top + 10)); c.LineTo(g.P(18, top + 10));
                    c.EndFigure(true);
                }
                var ring = Sub(g.Circle(49, 44, 24.5), g.Circle(49, 44, 16));
                return Sub(Add(body, bump), ring);
            }
            case GlyphKind.Photo:
            {
                var g = new G(r, 89, 82);
                var outer = RoundRect(g.R(0, 0, 89, 82), g.Len(15));
                var inner = RoundRect(g.R(10, 10, 69, 62), g.Len(4));
                var hill = new StreamGeometry();
                using (var c = hill.Open())
                {
                    var cur = g.P(-10.7, 70);
                    c.BeginFigure(cur, true);
                    TangentArc(c, ref cur, g.P(44.3, 37), g.P(99.3, 70), g.Len(24));
                    c.LineTo(g.P(99.3, 70)); c.LineTo(g.P(99.3, 90)); c.LineTo(g.P(-10.7, 90));
                    c.EndFigure(true);
                }
                return Add(Add(Sub(outer, inner), And(hill, inner)), g.Circle(25.5, 26.5, 8));
            }
            case GlyphKind.Mic:
            {
                var g = new G(r, 69, 89);
                var capsule = RoundRect(g.R(18.5, 0, 32, 54), g.Len(16));
                var holder = new StreamGeometry();
                using (var c = holder.Open())
                {
                    var rad = g.Len(29);
                    var center = g.P(34.5, 38);
                    c.BeginFigure(new Point(center.X - rad, center.Y), false);
                    c.ArcTo(new Point(center.X + rad, center.Y), new Size(rad, rad), 0, false, SweepDirection.CounterClockwise);
                    c.EndFigure(false);
                    c.BeginFigure(g.P(34.5, 67), false); c.LineTo(g.P(34.5, 84)); c.EndFigure(false);
                    c.BeginFigure(g.P(18, 84), false); c.LineTo(g.P(51, 84)); c.EndFigure(false);
                }
                return Add(capsule, Stroke(holder, g.Len(10)));
            }
            case GlyphKind.Send:
            {
                var g = new G(r, 53, 53);
                (double x, double y, double rad)[] pts = [(-1.7, -3.8, 3.5), (57, 26.5, 4), (-1.7, 56.8, 3.5), (9, 31.5, 1.5), (29, 26.5, 0.5), (9, 21.5, 1.5)];
                Point Mid((double x, double y, double rad) a, (double x, double y, double rad) b) => g.P((a.x + b.x) / 2, (a.y + b.y) / 2);
                var s = new StreamGeometry();
                using (var c = s.Open())
                {
                    var n = pts.Length;
                    var cur = Mid(pts[n - 1], pts[0]);
                    c.BeginFigure(cur, true);
                    for (var i = 0; i < n; i++)
                    {
                        var p = pts[i]; var next = pts[(i + 1) % n];
                        TangentArc(c, ref cur, g.P(p.x, p.y), Mid(p, next), g.Len(p.rad));
                    }
                    c.EndFigure(true);
                }
                return s;
            }
            case GlyphKind.Smiley:
            {
                // a solid face with the eyes and smile cut out, like the phone app's
                var d = Math.Min(r.Width, r.Height);
                var cx = r.X + r.Width / 2; var cy = r.Y + r.Height / 2;
                Geometry face = new EllipseGeometry(new Rect(cx - d / 2, cy - d / 2, d, d));
                foreach (var sx in new[] { -1, 1 })
                {
                    var ew = d * 0.11; var eh = d * 0.18;
                    var ex = cx + sx * d * 0.165; var ey = cy - d * 0.09;
                    face = Sub(face, new RectangleGeometry(new Rect(ex - ew / 2, ey - eh / 2, ew, eh), ew / 2, ew / 2));
                }
                var rad = d * 0.31; var scy = cy - d * 0.06;
                var arc = new StreamGeometry();
                using (var c = arc.Open())
                {
                    double a0 = 38 * Math.PI / 180, a1 = 142 * Math.PI / 180;
                    c.BeginFigure(new Point(cx + rad * Math.Cos(a0), scy + rad * Math.Sin(a0)), false);
                    c.ArcTo(new Point(cx + rad * Math.Cos(a1), scy + rad * Math.Sin(a1)), new Size(rad, rad), 0, false, SweepDirection.Clockwise);
                    c.EndFigure(false);
                }
                return Sub(face, Stroke(arc, d * 0.075));
            }
            case GlyphKind.Search:
            {
                // a magnifier with the weight of the Mac app's 18 pt medium one: 1.9 pt ring, a heavier 2.4 pt handle
                var g = new G(r, 17.5, 17.5);
                var ring = new EllipseGeometry(new Rect(g.P(0.95, 0.95), g.P(13.25, 13.25)));
                var handle = new StreamGeometry();
                using (var c = handle.Open()) { c.BeginFigure(g.P(11.45, 11.45), false); c.LineTo(g.P(16.3, 16.3)); c.EndFigure(false); }
                return Add(Stroke(ring, g.Len(1.9)), Stroke(handle, g.Len(2.4)));
            }
            case GlyphKind.Info:
            {
                // an "i" in a 1.8 pt ring: a round dot, a stem with a short flag at the top-left and a foot
                var g = new G(r, 18.25, 18.25);
                const double c0 = 9.125;
                Geometry shape = Stroke(new EllipseGeometry(new Rect(g.P(0.9, 0.9), g.P(17.35, 17.35))), g.Len(1.8));
                shape = Add(shape, g.Circle(c0, 5.3, 1.2));
                Geometry Bar(double x0, double y0, double x1, double y1) => new RectangleGeometry(new Rect(g.P(x0, y0), g.P(x1, y1)), g.Len(0.25), g.Len(0.25));
                shape = Add(shape, Bar(c0 - 2.55, 7.7, c0 + 0.7, 8.85));
                shape = Add(shape, Bar(c0 - 0.7, 7.7, c0 + 0.7, 13.95));
                shape = Add(shape, Bar(c0 - 2.6, 12.75, c0 + 2.6, 13.95));
                return shape;
            }
            default:
            {
                // the phone app's "new message" icon: a rounded square open at the top-right, a pencil stroke out of the gap
                var s = Math.Min(r.Width, r.Height);
                var w = s * 0.095;
                var p = new StreamGeometry();
                using (var c = p.Open())
                {
                    double x0 = s * 0.1, y0 = s * 0.14, x1 = s * 0.86, y1 = s * 0.9, rr = s * 0.24;
                    c.BeginFigure(new Point(s * 0.5, y0), false);
                    c.LineTo(new Point(x0 + rr, y0));
                    c.QuadraticBezierTo(new Point(x0, y0), new Point(x0, y0 + rr));
                    c.LineTo(new Point(x0, y1 - rr));
                    c.QuadraticBezierTo(new Point(x0, y1), new Point(x0 + rr, y1));
                    c.LineTo(new Point(x1 - rr, y1));
                    c.QuadraticBezierTo(new Point(x1, y1), new Point(x1, y1 - rr));
                    c.LineTo(new Point(x1, s * 0.54));
                    c.EndFigure(false);
                }
                var pen = new StreamGeometry();
                using (var c = pen.Open())
                {
                    c.BeginFigure(new Point(s * 0.46, s * 0.54), false);
                    c.LineTo(new Point(s * 0.9, s * 0.1));
                    c.EndFigure(false);
                }
                var outline = Add(Stroke(p, w), Stroke(pen, w * 1.15));
                outline.Transform = new TranslateTransform(r.X, r.Y);
                return outline;
            }
        }
    }

    Geometry? _geo;
    Size _geoSize;

    public override void Render(DrawingContext ctx)
    {
        var size = Bounds.Size;
        if (_geo == null || _geoSize != size) { _geo = Build(_kind, new Rect(size)); _geoSize = size; }
        ctx.DrawGeometry(_fill ?? Th.PrimaryB, null, _geo);
    }
}

/// The GIF button: a rounded rectangle with "GIF" cut out of it.
public sealed class GifBadge : Control
{
    IBrush? _fill;
    public IBrush? Fill { get => _fill; set { _fill = value; InvalidateVisual(); } }
    public GifBadge(IBrush? fill) { _fill = fill; Width = 23; Height = 18; IsHitTestVisible = false; }

    public override void Render(DrawingContext ctx)
    {
        var box = new RectangleGeometry(new Rect(Bounds.Size), 4.5, 4.5);
        var text = new FormattedText("GIF", System.Globalization.CultureInfo.InvariantCulture, FlowDirection.LeftToRight,
            new Typeface(Th.Font, FontStyle.Normal, FontWeight.Black), 9.5, Brushes.Black);
        var tg = text.BuildGeometry(new Point((Bounds.Width - text.Width) / 2 + 0.35, (Bounds.Height - text.Height) / 2 + 0.35));
        ctx.DrawGeometry(_fill ?? Th.PrimaryB, null, tg == null ? box : new CombinedGeometry(GeometryCombineMode.Exclude, box, tg));
    }
}

/// A small spinning arc, like macOS' mini progress indicator.
public sealed class Spinner : Control
{
    readonly DispatcherTimer _timer;
    double _angle;
    public IBrush? Stroke { get; set; }

    public Spinner(double size = 14)
    {
        Width = Height = size;
        _timer = new DispatcherTimer(TimeSpan.FromMilliseconds(16), DispatcherPriority.Render, (_, _) => { _angle = (_angle + 7) % 360; InvalidateVisual(); });
        AttachedToVisualTree += (_, _) => _timer.Start();
        DetachedFromVisualTree += (_, _) => _timer.Stop();
    }

    public override void Render(DrawingContext ctx)
    {
        var s = Math.Min(Bounds.Width, Bounds.Height);
        var w = Math.Max(1.5, s / 8);
        var r = s / 2 - w / 2;
        var c = new Point(Bounds.Width / 2, Bounds.Height / 2);
        var g = new StreamGeometry();
        using (var x = g.Open())
        {
            double a0 = _angle * Math.PI / 180, a1 = a0 + Math.PI * 1.5;
            x.BeginFigure(new Point(c.X + r * Math.Cos(a0), c.Y + r * Math.Sin(a0)), false);
            x.ArcTo(new Point(c.X + r * Math.Cos(a1), c.Y + r * Math.Sin(a1)), new Size(r, r), 0, true, SweepDirection.Clockwise);
            x.EndFigure(false);
        }
        ctx.DrawGeometry(null, new Pen(Stroke ?? Th.SecondaryB, w, lineCap: PenLineCap.Round), g);
    }
}

/// A bare icon that dims a little under the mouse and runs `action` on click (the Mac app's PlainIconButtonStyle).
public class IconButton : Border
{
    public Action? Action;
    bool _pressed;

    public IconButton(Control content, Action? action = null, string? tip = null)
    {
        Child = content;
        Action = action;
        Background = Brushes.Transparent;
        Cursor = new Cursor(StandardCursorType.Hand);
        if (tip != null) ToolTip.SetTip(this, tip);
        Transitions = [new Avalonia.Animation.DoubleTransition { Property = OpacityProperty, Duration = TimeSpan.FromMilliseconds(120) }];
        PointerEntered += (_, _) => Opacity = 0.75;
        PointerExited += (_, _) => { Opacity = 1; _pressed = false; };
        PointerPressed += (_, e) => { if (e.GetCurrentPoint(this).Properties.IsLeftButtonPressed) { _pressed = true; e.Handled = true; } };
        PointerReleased += (_, e) =>
        {
            if (!_pressed) return;
            _pressed = false;
            var p = e.GetPosition(this);
            if (new Rect(Bounds.Size).Contains(p)) { e.Handled = true; Action?.Invoke(); }
        };
    }
}

public static class Interact
{
    /// left click anywhere inside `c` (press and release over it)
    public static T OnTap<T>(this T c, Action<PointerReleasedEventArgs> action) where T : Control
    {
        var pressed = false;
        if (c is Panel { Background: null } p) p.Background = Brushes.Transparent;
        if (c is Border { Background: null } b) b.Background = Brushes.Transparent;
        c.PointerPressed += (_, e) => { if (e.GetCurrentPoint(c).Properties.IsLeftButtonPressed) pressed = true; };
        c.PointerReleased += (_, e) =>
        {
            if (!pressed || e.InitialPressMouseButton != MouseButton.Left) return;
            pressed = false;
            if (new Rect(c.Bounds.Size).Contains(e.GetPosition(c))) action(e);
        };
        c.PointerCaptureLost += (_, _) => pressed = false;
        return c;
    }

    public static T OnTap<T>(this T c, Action action) where T : Control => c.OnTap(_ => action());

    /// `on(true)` when the mouse enters, `on(false)` when it leaves
    public static T OnHover<T>(this T c, Action<bool> on) where T : Control
    {
        c.PointerEntered += (_, _) => on(true);
        c.PointerExited += (_, _) => on(false);
        return c;
    }
}
