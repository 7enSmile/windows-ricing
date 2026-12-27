// Suppresses the Start menu/search panel for a lone Windows-key tap or hold,
// while keeping the key usable as a modifier for Win+... shortcuts.
//
// Windows activates Start when Win is released without any other key event.
// The guard lets the physical Win down through, and on a lone release injects
// an unassigned mask key (the same idea as AutoHotkey's MenuMaskKey) before
// releasing Win. Any real key press during the hold marks the gesture as a
// shortcut, so normal Win shortcuts are not masked.
using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading;

static class WinKeyGuard
{
    private const int WH_KEYBOARD_LL = 13;
    private const int WM_KEYDOWN = 0x0100;
    private const int WM_KEYUP = 0x0101;
    private const int WM_SYSKEYDOWN = 0x0104;
    private const int WM_SYSKEYUP = 0x0105;
    private const uint VK_LWIN = 0x5B;
    private const uint VK_RWIN = 0x5C;
    private const uint VK_MASK = 0xE8;
    private const uint KEYEVENTF_KEYUP = 0x0002;
    private const ulong ReleaseMarker = 0x57494E4B45594755UL; // "WINKEYGU"
    private static readonly bool DebugMode =
        Environment.GetEnvironmentVariable("KOMOREBI_WINKEY_GUARD_DEBUG") == "1";

    private delegate IntPtr HookProc(int nCode, IntPtr wParam, IntPtr lParam);

    [StructLayout(LayoutKind.Sequential)]
    private struct KBDLLHOOKSTRUCT
    {
        public uint vkCode;
        public uint scanCode;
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
        public int x;
        public int y;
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
    private static extern void keybd_event(byte bVk, byte bScan, uint dwFlags, UIntPtr dwExtraInfo);

    private static HookProc hookCallback;
    private static bool winDown;
    private static bool usedAsModifier;

    private static string LogPath
    {
        get { return Path.Combine(Path.GetTempPath(), "komorebi-winkey-guard.log"); }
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

    private static bool IsWinKey(uint vk)
    {
        return vk == VK_LWIN || vk == VK_RWIN;
    }

    private static IntPtr OnKeyboard(int nCode, IntPtr wParam, IntPtr lParam)
    {
        if (nCode >= 0)
        {
            KBDLLHOOKSTRUCT data = (KBDLLHOOKSTRUCT)Marshal.PtrToStructure(lParam, typeof(KBDLLHOOKSTRUCT));
            int message = wParam.ToInt32();
            bool down = message == WM_KEYDOWN || message == WM_SYSKEYDOWN;
            bool up = message == WM_KEYUP || message == WM_SYSKEYUP;
            bool isWin = IsWinKey(data.vkCode);

            if (down && isWin)
            {
                if (!winDown)
                {
                    winDown = true;
                    usedAsModifier = false;
                    if (DebugMode) Log("Win down vk=" + data.vkCode);
                }
            }
            else if (down && winDown && data.vkCode != VK_MASK && !isWin)
            {
                usedAsModifier = true;
                if (DebugMode) Log("Win used as modifier with vk=" + data.vkCode);
            }
            else if (up && isWin)
            {
                bool ownRelease = data.dwExtraInfo.ToUInt64() == ReleaseMarker;
                bool lone = winDown && !usedAsModifier && !ownRelease;
                if (DebugMode) Log("Win up vk=" + data.vkCode + " lone=" + lone + " own=" + ownRelease);
                if (!ownRelease)
                {
                    winDown = false;
                    usedAsModifier = false;
                    if (lone)
                    {
                        // Mask the release gesture so Explorer does not open Start.
                        // Our synthetic Win-up carries a marker and is passed through.
                        keybd_event((byte)VK_MASK, 0, 0, UIntPtr.Zero);
                        keybd_event((byte)VK_MASK, 0, KEYEVENTF_KEYUP, UIntPtr.Zero);
                        keybd_event((byte)data.vkCode, 0, KEYEVENTF_KEYUP, new UIntPtr(ReleaseMarker));
                        return new IntPtr(1);
                    }
                }
            }
        }
        return CallNextHookEx(IntPtr.Zero, nCode, wParam, lParam);
    }

    private static void Main()
    {
        bool created;
        using (Mutex mutex = new Mutex(true, "Local\\KomorebiWinKeyGuard", out created))
        {
            if (!created)
            {
                return;
            }
            hookCallback = new HookProc(OnKeyboard);
            IntPtr hook = SetWindowsHookEx(WH_KEYBOARD_LL, hookCallback, GetModuleHandle(null), 0);
            if (hook == IntPtr.Zero)
            {
                Log("keyboard hook failed: " + Marshal.GetLastWin32Error());
                return;
            }
            Log("Win-key Start-menu guard started");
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
