using Avalonia;
using Avalonia.Media.Imaging;
using Messenger.Core;

namespace Messenger.UI;

/// Decoded images by URL and display size, capped by memory like the Mac app's NSCache.
public sealed class ImageCache
{
    public static readonly ImageCache Shared = new();
    readonly Dictionary<string, (Bitmap Image, long Cost, long Used)> _cache = new();
    readonly Dictionary<string, Task<Bitmap?>> _inflight = new();
    long _total, _clock;
    const long Limit = 100L << 20;
    public static double Scale = 1.5;

    public void Clear()
    {
        lock (_cache) { _cache.Clear(); _total = 0; }
    }

    static int? Pixels(double? points)
    {
        if (points is not > 0) return null;
        var px = (int)Math.Ceiling(points.Value * Scale);
        return (px + 127) / 128 * 128;
    }

    static string Key(Uri url, int? px) => $"{url}#{px ?? 0}";

    public Bitmap? Cached(Uri url, double? maxPoint = null)
    {
        lock (_cache)
        {
            var k = Key(url, Pixels(maxPoint));
            if (!_cache.TryGetValue(k, out var e)) return null;
            _cache[k] = e with { Used = ++_clock };
            return e.Image;
        }
    }

    public Task<Bitmap?> Load(Uri url, double? maxPoint = null)
    {
        var px = Pixels(maxPoint);
        var key = Key(url, px);
        if (Cached(url, maxPoint) is { } c) return Task.FromResult<Bitmap?>(c);
        lock (_inflight)
        {
            if (_inflight.TryGetValue(key, out var t)) return t;
            t = Task.Run(async () =>
            {
                try
                {
                    var data = await Engine.Http.GetByteArrayAsync(url);
                    var bmp = Decode(data, px);
                    if (bmp != null)
                    {
                        var cost = (long)bmp.PixelSize.Width * bmp.PixelSize.Height * 4;
                        lock (_cache)
                        {
                            _cache[key] = (bmp, cost, ++_clock);
                            _total += cost;
                            while (_total > Limit && _cache.Count > 1)
                            {
                                var oldest = _cache.MinBy(kv => kv.Value.Used);
                                _cache.Remove(oldest.Key);
                                _total -= oldest.Value.Cost;
                            }
                        }
                    }
                    return bmp;
                }
                catch { return null; }
                finally { lock (_inflight) _inflight.Remove(key); }
            });
            _inflight[key] = t;
            return t;
        }
    }

    public static Bitmap? Decode(byte[] data, int? maxPixel)
    {
        try
        {
            using var ms = new MemoryStream(data);
            var full = new Bitmap(ms);
            if (maxPixel is not { } m) return full;
            var w = full.PixelSize.Width; var h = full.PixelSize.Height;
            var longest = Math.Max(w, h);
            if (longest <= m) return full;
            var s = (double)m / longest;
            var scaled = full.CreateScaledBitmap(new PixelSize(Math.Max(1, (int)(w * s)), Math.Max(1, (int)(h * s))), BitmapInterpolationMode.HighQuality);
            full.Dispose();
            return scaled;
        }
        catch { return null; }
    }
}
