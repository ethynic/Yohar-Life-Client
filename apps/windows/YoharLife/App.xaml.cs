using Microsoft.UI.Xaml;
using Microsoft.Windows.AppLifecycle;
using System.Security.Cryptography;
using System.Text;

namespace YoharLife;

public partial class App : Application
{
    private Window? window;

    public App() => InitializeComponent();

    protected override async void OnLaunched(LaunchActivatedEventArgs args)
    {
        var activation = AppInstance.GetCurrent().GetActivatedEventArgs();
        var dataDirectory = Environment.GetEnvironmentVariable("YOHAR_LIFE_DATA_DIR");
        var instanceKey = string.IsNullOrWhiteSpace(dataDirectory) ? "YoharLife" :
            "YoharLife-" + Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(Path.GetFullPath(dataDirectory).ToUpperInvariant())))[..16];
        var instance = AppInstance.FindOrRegisterForKey(instanceKey);
        if (!instance.IsCurrent)
        {
            await instance.RedirectActivationToAsync(activation);
            Exit();
            return;
        }
        window = new MainWindow();
        instance.Activated += (_, _) => window.DispatcherQueue.TryEnqueue(() => window.Activate());
        window.Activate();
    }
}
