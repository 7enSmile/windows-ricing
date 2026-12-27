// Blocks a title-bar double-click from maximizing/restoring a top-level window.
// Ordinary clicks, dragging, single clicks on inactive windows, buttons and the
// rest of the mouse input are passed through unchanged.
using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading;

static class NoTitlebarMaximize
{
    private const int WH_MOUSE_LL = 14;
    private const int WM_LBUTTONDOWN = 0x0201;
    private const int WM_LBUTTONUP = 0x0202;
    private const uint GA_ROOT = 2;
    private const int GWL_STYLE = -16;
    private const int WS_CHILD = 0x40000000;
    private const int WS_CAPTION = 0x00C00000;
    private const int WS_MAXIMIZEBOX = 0x00010000;
    private const uint WM_NCHITTEST = 0x0084;
    private const int HTCAPTION = 2;
    private const int SM_CXDOUBLECLK = 36;
    private const int SM_CYDOUBLECLK = 37;
    private const uint SMTO_ABORTIFHUNG = 0x0002;

    private delegate IntPtr HookProc(int nCode, IntPtr wParam, IntPtr lParam);

    [StructLayout(LayoutKind.Sequential)]
    private struct POINT
    {
        public int X;
        public int Y;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct MSLLHOOKSTRUCT
    {
        public POINT pt;
        public uint mouseData;
        public uint flags;
        public uint time;
        public UIntPtr dwExtraInfo;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct MSG
    {
        public IntPtr hwnd;
        public uint message;
        public UIntPtr wParam;
        public IntPtr lParam;
        public uint time;
        public POINT pt;
        public uint lPrivate;
    }

    [DllImport("user32.dll", SetLastError = true)]
    private static extern IntPtr SetWindowsHookEx(int idHook, HookProc lpfn, IntPtr hMod, uint dwThreadId);

    [DllImport("user32.dll")]
    private static extern bool UnhookWindowsHookEx(IntPtr hhk);

    [DllImport("user32.dll")]
    private static extern IntPtr CallNextHookEx(IntPtr hhk, int nCode, IntPtr wParam, IntPtr lParam);

    [DllImport("user32.dll")]
    private static extern int GetMessage(out MSG lpMsg, IntPtr hWnd, uint wMsgFilterMin, uint wMsgFilterMax);

    [DllImport("user32.dll")]
    private static extern bool TranslateMessage(ref MSG lpMsg);

    [DllImport("user32.dll")]
    private static extern IntPtr DispatchMessage(ref MSG lpMsg);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
    private static extern IntPtr GetModuleHandle(string lpModuleName);

    [DllImport("user32.dll")]
    private static extern IntPtr WindowFromPoint(POINT point);

    [DllImport("user32.dll")]
    private static extern IntPtr GetAncestor(IntPtr hwnd, uint flags);

    [DllImport("user32.dll")]
    private static extern bool IsWindowVisible(IntPtr hwnd);

    [DllImport("user32.dll")]
    private static extern bool IsIconic(IntPtr hwnd);

    [DllImport("user32.dll")]
    private static extern bool IsZoomed(IntPtr hwnd);

    [DllImport("user32.dll", EntryPoint = "GetWindowLongPtrW")]
    private static extern IntPtr GetWindowLongPtr(IntPtr hwnd, int index);

    [DllImport("user32.dll")]
    private static extern bool ScreenToClient(IntPtr hwnd, ref POINT point);

    [DllImport("user32.dll")]
    private static extern IntPtr SendMessageTimeout(
        IntPtr hwnd, uint message, IntPtr wParam, IntPtr lParam,
        uint flags, uint timeout, out IntPtr result);

    [DllImport("user32.dll")]
    private static extern int GetDoubleClickTime();

    [DllImport("user32.dll")]
    private static extern int GetSystemMetrics(int index);

    [DllImport("user32.dll")]
    private static extern bool SetProcessDpiAwarenessContext(IntPtr dpiContext);

    [DllImport("user32.dll")]
    private static extern bool SetProcessDPIAware();

    private static HookProc hookCallback;
    private static readonly bool DebugMode =
        Environment.GetEnvironmentVariable("KOMOREBI_GUARD_DEBUG") == "1";
    private static bool lastWasTitlebar;
    private static IntPtr lastHwnd;
    private static uint lastTime;
    private static int lastX;
    private static int lastY;
    private static bool swallowUp;

    private static string LogPath
    {
        get { return Path.Combine(Path.GetTempPath(), "komorebi-no-titlebar-maximize.log"); }
    }

    private static void Log(string message)
    {
        try
        {
            File.AppendAllText(LogPath, DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss.fff") + " " + message + "\r\n");
        }
        catch
        {
        }
    }

    private static IntPtr TitlebarWindowAt(POINT point)
    {
        IntPtr child = WindowFromPoint(point);
        if (child == IntPtr.Zero)
        {
            if (DebugMode) Log("no window under point " + point.X + "," + point.Y);
            return IntPtr.Zero;
        }
        IntPtr hwnd = GetAncestor(child, GA_ROOT);
        if (hwnd == IntPtr.Zero || !IsWindowVisible(hwnd) || IsIconic(hwnd))
        {
            if (DebugMode) Log("root filtered child=" + child + " root=" + hwnd);
            return IntPtr.Zero;
        }
        // A window that is already natively maximized may still be restored
        // with a double-click. Only the dangerous maximize transition is blocked.
        if (IsZoomed(hwnd))
        {
            if (DebugMode) Log("already maximized, restore allowed root=" + hwnd);
            return IntPtr.Zero;
        }
        long style = GetWindowLongPtr(hwnd, GWL_STYLE).ToInt64();
        if ((style & WS_CHILD) != 0)
        {
            if (DebugMode) Log("child style filtered root=" + hwnd + " style=" + style);
            return IntPtr.Zero;
        }
        if ((style & WS_CAPTION) != WS_CAPTION || (style & WS_MAXIMIZEBOX) == 0)
        {
            if (DebugMode) Log("style filtered root=" + hwnd + " style=" + style);
            return IntPtr.Zero;
        }
        // WM_NCHITTEST expects screen coordinates in lParam.
        int packed = ((point.Y & 0xFFFF) << 16) | (point.X & 0xFFFF);
        IntPtr result;
        IntPtr ok = SendMessageTimeout(
            hwnd, WM_NCHITTEST, IntPtr.Zero, new IntPtr(packed),
            SMTO_ABORTIFHUNG, 60, out result);
        if (ok == IntPtr.Zero || result.ToInt64() != HTCAPTION)
        {
            if (DebugMode) Log("nchittest filtered root=" + hwnd + " screen=" + point.X + "," + point.Y + " ok=" + ok + " result=" + result.ToInt64());
            return IntPtr.Zero;
        }
        if (DebugMode) Log("titlebar root=" + hwnd + " at " + point.X + "," + point.Y);
        return hwnd;
    }

    private static IntPtr OnMouse(int nCode, IntPtr wParam, IntPtr lParam)
    {
        if (nCode >= 0)
        {
            int message = wParam.ToInt32();
            if (message == WM_LBUTTONDOWN)
            {
                MSLLHOOKSTRUCT data = (MSLLHOOKSTRUCT)Marshal.PtrToStructure(lParam, typeof(MSLLHOOKSTRUCT));
                IntPtr hwnd = TitlebarWindowAt(data.pt);
                if (hwnd != IntPtr.Zero)
                {
                    uint elapsed = unchecked((uint)(data.time - lastTime));
                    int doubleWidth = GetSystemMetrics(SM_CXDOUBLECLK);
                    int doubleHeight = GetSystemMetrics(SM_CYDOUBLECLK);
                    bool repeated = lastWasTitlebar && lastHwnd == hwnd &&
                        elapsed <= (uint)GetDoubleClickTime() &&
                        Math.Abs(data.pt.X - lastX) * 2 <= doubleWidth &&
                        Math.Abs(data.pt.Y - lastY) * 2 <= doubleHeight;
                    if (DebugMode) Log("down " + data.pt.X + "," + data.pt.Y + " hwnd=" + hwnd + " elapsed=" + elapsed + " repeated=" + repeated);
                    if (repeated)
                    {
                        // Drop the second down (and its up) before Windows can
                        // turn it into WM_NCLBUTTONDBLCLK/SC_MAXIMIZE.
                        swallowUp = true;
                        return new IntPtr(1);
                    }
                    lastWasTitlebar = true;
                    lastHwnd = hwnd;
                    lastTime = data.time;
                    lastX = data.pt.X;
                    lastY = data.pt.Y;
                }
                else
                {
                    lastWasTitlebar = false;
                }
            }
            else if (message == WM_LBUTTONUP && swallowUp)
            {
                swallowUp = false;
                return new IntPtr(1);
            }
        }
        return CallNextHookEx(IntPtr.Zero, nCode, wParam, lParam);
    }

    private static void Main()
    {
        try
        {
            if (!SetProcessDpiAwarenessContext(new IntPtr(-4)))
            {
                SetProcessDPIAware();
            }
        }
        catch
        {
            try { SetProcessDPIAware(); } catch { }
        }
        bool created;
        using (Mutex mutex = new Mutex(true, "Local\\KomorebiNoTitlebarMaximize", out created))
        {
            if (!created)
            {
                return;
            }
            hookCallback = new HookProc(OnMouse);
            IntPtr hook = SetWindowsHookEx(WH_MOUSE_LL, hookCallback, GetModuleHandle(null), 0);
            if (hook == IntPtr.Zero)
            {
                Log("hook failed: " + Marshal.GetLastWin32Error());
                return;
            }
            Log("titlebar maximize guard started");
            try
            {
                MSG message;
                while (GetMessage(out message, IntPtr.Zero, 0, 0) > 0)
                {
                    TranslateMessage(ref message);
                    DispatchMessage(ref message);
                }
            }
            finally
            {
                UnhookWindowsHookEx(hook);
            }
        }
    }
}
