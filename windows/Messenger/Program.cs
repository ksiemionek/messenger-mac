using Avalonia;
using Avalonia.Media;
using Avalonia.Threading;

namespace Messenger;

static class Program
{
    [STAThread]
    public static void Main(string[] args)
    {
        // one copy at a time: a second launch just brings the running one forward
        if (!SingleInstance.Claim()) return;
        AppDomain.CurrentDomain.UnhandledException += (_, e) => LogCrash(e.ExceptionObject as Exception);
        TaskScheduler.UnobservedTaskException += (_, e) => { LogCrash(e.Exception); e.SetObserved(); };
        BuildAvaloniaApp().AfterSetup(_ =>
        {
            // a bug in one view shouldn't take the whole app down: log it and carry on
            Dispatcher.UIThread.UnhandledException += (_, e) => { LogCrash(e.Exception); e.Handled = true; };
        }).StartWithClassicDesktopLifetime(args);
    }

    /// Appends the error to crash.log next to the app's data, for bug reports.
    public static void LogCrash(Exception? e)
    {
        if (e == null) return;
        try
        {
            Console.Error.WriteLine(e);
            File.AppendAllText(Path.Combine(Engine.DataDir, "crash.log"), $"--- {DateTime.Now:yyyy-MM-dd HH:mm:ss} v{Updater.Current}\n{e}\n\n");
        }
        catch { }
    }

    public static AppBuilder BuildAvaloniaApp() => AppBuilder.Configure<App>()
        .UsePlatformDetect()
        .With(OperatingSystem.IsMacOS() ? new FontManagerOptions { DefaultFamilyName = UI.Th.MacFont } : new FontManagerOptions())
        .With(new Win32PlatformOptions { RenderingMode = [Win32RenderingMode.AngleEgl, Win32RenderingMode.Software] })
        .LogToTrace();
}
