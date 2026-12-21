using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using System.Diagnostics;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace StreamPick;

internal record Request(int Version, Guid RequestId, string PageUrl, string Title, string? MediaUrl = null)
{
    [JsonIgnore] public string Source => MediaUrl ?? PageUrl;

    public static bool ValidUrl(string? url) =>
        url is { Length: > 0 and <= 16384 } && !url.Any(char.IsControl)
        && Uri.TryCreate(url, UriKind.Absolute, out var uri)
        && uri.Scheme is "https" or "http" && uri.UserInfo == "" && uri.Host != "";

    public bool Valid => Version == 1 && RequestId != Guid.Empty && Title is { Length: <= 512 }
        && ValidUrl(PageUrl) && (MediaUrl == null || ValidUrl(MediaUrl));
}

internal static class Storage
{
    public static readonly string Root = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "StreamPick");
    public static readonly string Inbox = Path.Combine(Root, "Inbox");
    public static readonly JsonSerializerOptions Json = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        UnmappedMemberHandling = JsonUnmappedMemberHandling.Disallow,
        IgnoreReadOnlyProperties = true
    };

    public static void Save<T>(string path, T value)
    {
        string temp = path + "." + Guid.NewGuid().ToString("N") + ".tmp";
        try
        {
            File.WriteAllBytes(temp, JsonSerializer.SerializeToUtf8Bytes(value, Json));
            File.Move(temp, path, true);
        }
        finally { File.Delete(temp); }
    }
}

public partial class App : Application
{
    private Window? window;
    private const string Origin = "chrome-extension://kopdcdobpahlbolbclhjkcinmmfdolok/";

    [STAThread]
    public static void Main(string[] args)
    {
        Directory.CreateDirectory(Storage.Inbox);
        if (args.Length != 0)
        {
            if (args[0] == Origin) Receive();
            return;
        }

        using var instance = new Mutex(true, @"Local\StreamPick-Desktop", out bool first);
        if (!first)
        {
            File.WriteAllText(Path.Combine(Storage.Root, "activate"), "");
            return;
        }
        WinRT.ComWrappersSupport.InitializeComWrappers();
        Start(initialization =>
        {
            SynchronizationContext.SetSynchronizationContext(
                new DispatcherQueueSynchronizationContext(DispatcherQueue.GetForCurrentThread()));
            _ = new App();
        });
    }

    private static void Receive()
    {
        // A single Native Messaging request per process. A durable handoff precedes the ACK.
        byte[] reply;
        try
        {
            using var input = Console.OpenStandardInput();
            byte[] header = new byte[4];
            input.ReadExactly(header);
            int size = BitConverter.ToInt32(header);
            if (size is < 1 or > 65536) throw new InvalidDataException();
            byte[] bytes = new byte[size];
            input.ReadExactly(bytes);
            var request = JsonSerializer.Deserialize<Request>(bytes, Storage.Json);
            if (request?.Valid != true) throw new InvalidDataException();
            Storage.Save(Path.Combine(Storage.Inbox, request.RequestId + ".json"), request);
            // Use the shell to launch outside the browser's short-lived host process tree.
            if (!Mutex.TryOpenExisting(@"Local\StreamPick-Desktop", out var running))
            {
                var explorer = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows), "explorer.exe");
                Process.Start(new ProcessStartInfo(explorer) { ArgumentList = { Environment.ProcessPath! } });
            }
            running?.Dispose();
            reply = JsonSerializer.SerializeToUtf8Bytes(new { ok = true, taskId = request.RequestId });
        }
        catch
        {
            reply = JsonSerializer.SerializeToUtf8Bytes(new { ok = false, error = "导入失败，请检查链接及本机应用。" });
        }
        using var output = Console.OpenStandardOutput();
        output.Write(BitConverter.GetBytes(reply.Length));
        output.Write(reply);
        output.Flush();
    }

    public App() => InitializeComponent();

    protected override void OnLaunched(LaunchActivatedEventArgs args)
    {
        window = new MainWindow();
        window.Activate();
    }
}
