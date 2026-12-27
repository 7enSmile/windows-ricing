// Keeps Komorebi's tile area aligned with the visible screen when the Windows
// taskbar is hidden or shown. Komorebi 0.1.41 applies only the top offset when
// the work area changes, so its tiles can extend below the screen when the
// taskbar (and therefore the work-area bottom) disappears.
using System;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

static class WorkAreaGuard
{
    private const int BottomOffsetWhenTaskbarVisible = 0;
    private const uint MONITOR_DEFAULTTOPRIMARY = 1;

    private delegate bool EnumWindowsProc(IntPtr hwnd, IntPtr lParam);

    [StructLayout(LayoutKind.Sequential)]
    private struct POINT
    {
        public int X;
        public int Y;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct RECT
    {
        public int Left;
        public int Top;
        public int Right;
        public int Bottom;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct MONITORINFO
    {
        public uint cbSize;
        public RECT rcMonitor;
        public RECT rcWork;
        public uint dwFlags;
    }

    [DllImport("user32.dll")]
    private static extern IntPtr MonitorFromPoint(POINT point, uint flags);

    [DllImport("user32.dll")]
    private static extern bool GetMonitorInfo(IntPtr monitor, ref MONITORINFO info);

    [DllImport("user32.dll")]
    private static extern IntPtr FindWindow(string className, string windowTitle);

    [DllImport("user32.dll")]
    private static extern bool EnumWindows(EnumWindowsProc callback, IntPtr lParam);

    [DllImport("user32.dll")]
    private static extern bool IsWindowVisible(IntPtr hwnd);

    [DllImport("user32.dll")]
    private static extern bool GetWindowRect(IntPtr hwnd, out RECT rect);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern int GetClassName(IntPtr hwnd, StringBuilder className, int maxCount);

    [DllImport("user32.dll")]
    private static extern uint GetDpiForSystem();

    [DllImport("user32.dll")]
    private static extern bool SetProcessDpiAwarenessContext(IntPtr dpiContext);

    [DllImport("user32.dll")]
    private static extern bool SetProcessDPIAware();

    private static string LogPath
    {
        get { return Path.Combine(Path.GetTempPath(), "komorebi-workarea-guard.log"); }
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

    private static bool GetPrimaryMonitor(out MONITORINFO info)
    {
        POINT origin;
        origin.X = 0;
        origin.Y = 0;
        IntPtr monitor = MonitorFromPoint(origin, MONITOR_DEFAULTTOPRIMARY);
        info = new MONITORINFO();
        info.cbSize = (uint)Marshal.SizeOf(typeof(MONITORINFO));
        return monitor != IntPtr.Zero && GetMonitorInfo(monitor, ref info);
    }

    private static void EnableDpiAwareness()
    {
        try
        {
            // PER_MONITOR_AWARE_V2: window/monitor rectangles are in physical
            // pixels, the same units Komorebi uses for its offsets.
            if (!SetProcessDpiAwarenessContext(new IntPtr(-4)))
            {
                SetProcessDPIAware();
            }
        }
        catch
        {
            try { SetProcessDPIAware(); } catch { }
        }
    }

    private static int FallbackTopHeight()
    {
        try
        {
            uint dpi = GetDpiForSystem();
            if (dpi >= 96 && dpi <= 480)
            {
                return (int)Math.Ceiling(26.0 * dpi / 96.0);
            }
        }
        catch
        {
        }
        return 26;
    }

    private static int MeasureTopbarHeight(RECT monitorRect)
    {
        int found = 0;
        int monitorWidth = monitorRect.Right - monitorRect.Left;
        EnumWindows(delegate(IntPtr hwnd, IntPtr lParam)
        {
            if (!IsWindowVisible(hwnd))
            {
                return true;
            }
            RECT rect;
            if (!GetWindowRect(hwnd, out rect))
            {
                return true;
            }
            int width = rect.Right - rect.Left;
            int height = rect.Bottom - rect.Top;
            if (rect.Left > monitorRect.Left + 2 || rect.Top > monitorRect.Top + 2 ||
                width < monitorWidth - 32 || height < 16 || height > 160)
            {
                return true;
            }
            StringBuilder className = new StringBuilder(128);
            GetClassName(hwnd, className, className.Capacity);
            if (className.ToString() == "Tauri Window")
            {
                found = height;
                return false;
            }
            return true;
        }, IntPtr.Zero);
        return found;
    }

    private static bool RunKomorebic(string komorebicPath, string arguments)
    {
        try
        {
            ProcessStartInfo start = new ProcessStartInfo(komorebicPath, arguments);
            start.UseShellExecute = false;
            start.CreateNoWindow = true;
            start.WindowStyle = ProcessWindowStyle.Hidden;
            using (Process process = Process.Start(start))
            {
                if (process == null)
                {
                    return false;
                }
                if (!process.WaitForExit(3000))
                {
                    try { process.Kill(); } catch { }
                    return false;
                }
                return process.ExitCode == 0;
            }
        }
        catch
        {
            return false;
        }
    }

    private static void Main()
    {
        EnableDpiAwareness();
        bool created;
        using (Mutex mutex = new Mutex(true, "Local\\KomorebiWorkAreaGuard", out created))
        {
            if (!created)
            {
                return;
            }
            string komorebic = Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),
                @"komorebi\bin\komorebic.exe");
            Log("work-area guard started");
            int appliedTop = -1;
            int appliedBottom = -1;
            bool reportedFailure = false;
            while (true)
            {
                try
                {
                    if (File.Exists(komorebic))
                    {
                        MONITORINFO info;
                        if (GetPrimaryMonitor(out info))
                        {
                            bool bottomHidden = info.rcWork.Bottom >= info.rcMonitor.Bottom;
                            int measuredTop = MeasureTopbarHeight(info.rcMonitor);
                            int desiredTop = measuredTop > 0 ? measuredTop : FallbackTopHeight();
                            // With the taskbar hidden, the same top and bottom
                            // offset gives matching visible wallpaper gaps on
                            // the sides and at the bottom at every DPI.
                            int desiredBottom = bottomHidden ? desiredTop : BottomOffsetWhenTaskbarVisible;
                            if (desiredTop != appliedTop || desiredBottom != appliedBottom)
                            {
                                string offsets = "0 " + desiredTop + " 0 " + desiredBottom;
                                bool offsetsOk = RunKomorebic(komorebic, "global-work-area-offset " + offsets);
                                bool retileOk = offsetsOk && RunKomorebic(komorebic, "retile");
                                if (offsetsOk && retileOk)
                                {
                                    appliedTop = desiredTop;
                                    appliedBottom = desiredBottom;
                                    reportedFailure = false;
                                    Log("taskbarHidden=" + bottomHidden + " workBottom=" + info.rcWork.Bottom +
                                        " monitorBottom=" + info.rcMonitor.Bottom + " barHeight=" +
                                        (measuredTop > 0 ? measuredTop.ToString() : "fallback " + desiredTop) +
                                        " -> offsets " + offsets + ", retiled");
                                }
                                else if (!reportedFailure)
                                {
                                    reportedFailure = true;
                                    Log("waiting for a running Komorebi to accept offsets " + offsets);
                                }
                            }
                        }
                    }
                }
                catch (Exception error)
                {
                    if (!reportedFailure)
                    {
                        reportedFailure = true;
                        Log("guard error: " + error.Message);
                    }
                }
                Thread.Sleep(250);
            }
        }
    }
}
