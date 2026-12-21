using System.Runtime.InteropServices;

namespace StreamPick;

// The WinUI dispatcher owns the window, the subclass and all notification updates.
internal sealed class TrayIcon : IDisposable
{
    private const uint Callback = 0x8000 + 41;
    private readonly WindowProc handler;
    private readonly uint taskbarCreated = RegisterWindowMessage("TaskbarCreated");
    private IconData data;
    private bool attached;

    public TrayIcon(nint window)
    {
        handler = OnMessage;
        data = new()
        {
            Size = (uint)Marshal.SizeOf<IconData>(), Window = window, Id = 1,
            Flags = 1 | 2 | 4, Message = Callback, Tip = "拾流",
            Icon = ExtractIcon(0, Environment.ProcessPath!, 0)
        };
        if (data.Icon > 1 && SetWindowSubclass(window, handler, 1, 0))
        {
            attached = true;
            Shell_NotifyIcon(0, ref data);
        }
    }

    public void Update(string status)
    {
        var text = "拾流 · " + status;
        if (!attached || data.Tip == text) return;
        data.Tip = text;
        Shell_NotifyIcon(1, ref data);
    }

    private nint OnMessage(nint window, uint msg, nuint wParam, nint lParam, nuint id, nuint context)
    {
        if (msg == Callback && lParam == 0x0202) // WM_LBUTTONUP
        {
            if (IsIconic(window)) ShowWindow(window, 9);
            SetForegroundWindow(window);
            return 0;
        }
        if (msg == taskbarCreated && msg != 0) Shell_NotifyIcon(0, ref data);
        return DefSubclassProc(window, msg, wParam, lParam);
    }

    public void Dispose()
    {
        if (attached)
        {
            Shell_NotifyIcon(2, ref data);
            RemoveWindowSubclass(data.Window, handler, 1);
            attached = false;
        }
        if (data.Icon > 1) DestroyIcon(data.Icon);
        data.Icon = 0;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct IconData
    {
        public uint Size;
        public nint Window;
        public uint Id, Flags, Message;
        public nint Icon;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string Tip;
        public uint State, StateMask;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 256)] public string Info;
        public uint Version;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 64)] public string InfoTitle;
        public uint InfoFlags;
        public Guid Guid;
        public nint BalloonIcon;
    }

    private delegate nint WindowProc(nint hwnd, uint msg, nuint wParam, nint lParam, nuint id, nuint data);
    [DllImport("comctl32.dll")] private static extern bool SetWindowSubclass(nint hwnd, WindowProc proc, nuint id, nuint data);
    [DllImport("comctl32.dll")] private static extern bool RemoveWindowSubclass(nint hwnd, WindowProc proc, nuint id);
    [DllImport("comctl32.dll")] private static extern nint DefSubclassProc(nint hwnd, uint msg, nuint wParam, nint lParam);
    [DllImport("shell32.dll", CharSet = CharSet.Unicode)] private static extern bool Shell_NotifyIcon(uint action, ref IconData data);
    [DllImport("shell32.dll", CharSet = CharSet.Unicode)] private static extern nint ExtractIcon(nint instance, string file, uint index);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern uint RegisterWindowMessage(string name);
    [DllImport("user32.dll")] private static extern bool IsIconic(nint hwnd);
    [DllImport("user32.dll")] private static extern bool ShowWindow(nint hwnd, int mode);
    [DllImport("user32.dll")] private static extern bool SetForegroundWindow(nint hwnd);
    [DllImport("user32.dll")] private static extern bool DestroyIcon(nint icon);
}
