// Suppresses the Start menu/search panel for a lone Windows-key tap or hold,
// while keeping the key usable as a modifier for Win+... shortcuts.
//
// Windows activates Start when Win is released without any other key event.
// The guard lets the physical Win down through, and on a lone release injects
// an unassigned mask key (the same idea as AutoHotkey's MenuMaskKey) before
// releasing Win. Any real key press during the hold marks the gesture as a
// shortcut, so normal Win shortcuts are not masked.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.IO.Pipes;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using Microsoft.Win32;

static class WinKeyGuard
{
    private const int WH_KEYBOARD_LL = 13;
    private const int WM_KEYDOWN = 0x0100;
    private const int WM_KEYUP = 0x0101;
    private const int WM_SYSKEYDOWN = 0x0104;
    private const int WM_SYSKEYUP = 0x0105;
    private const uint VK_LWIN = 0x5B;
    private const uint VK_RWIN = 0x5C;
    private const uint VK_CONTROL = 0x11;
    private const uint VK_MENU = 0x12;
    private const uint VK_SPACE = 0x20;
    private const uint VK_HOME = 0x24;
    private const uint VK_D = 0x44;
    private const uint VK_M = 0x4D;
    private const uint VK_F4 = 0x73;
    private const uint VK_MASK = 0xE8;
    private const uint KEYEVENTF_KEYUP = 0x0002;
    private const uint EVENT_SYSTEM_FOREGROUND = 0x0003;
    private const uint EVENT_SYSTEM_MINIMIZESTART = 0x0016;
    private const uint WINEVENT_OUTOFCONTEXT = 0x0000;
    private const uint WINEVENT_SKIPOWNPROCESS = 0x0002;
    private const uint WM_INPUTLANGCHANGEREQUEST = 0x0050;
    private const int SW_RESTORE = 9;
    private const int SW_SHOW = 5;
    private const string LanguagePipeName = "KomorebiInputLanguage";
    private const ulong ReleaseMarker = 0x57494E4B45594755UL; // "WINKEYGU"
    private const ulong FlowHotkeyMarker = 0x464C4F57484B31UL; // "FLOWHK1"
    private static readonly bool DebugMode =
        Environment.GetEnvironmentVariable("KOMOREBI_WINKEY_GUARD_DEBUG") == "1";

    private delegate IntPtr HookProc(int nCode, IntPtr wParam, IntPtr lParam);
    private delegate void WinEventDelegate(IntPtr hWinEventHook, uint eventType, IntPtr hwnd,
        int idObject, int idChild, uint dwEventThread, uint dwmsEventTime);
    private delegate bool EnumWindowsProc(IntPtr hwnd, IntPtr lParam);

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

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct PROCESSENTRY32
    {
        public uint dwSize;
        public uint cntUsage;
        public uint th32ProcessID;
        public IntPtr th32DefaultHeapID;
        public uint th32ModuleID;
        public uint cntThreads;
        public uint th32ParentProcessID;
        public int pcPriClassBase;
        public uint dwFlags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)]
        public string szExeFile;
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

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern IntPtr CreateToolhelp32Snapshot(uint dwFlags, uint th32ProcessID);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool Process32First(IntPtr hSnapshot, ref PROCESSENTRY32 lppe);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool Process32Next(IntPtr hSnapshot, ref PROCESSENTRY32 lppe);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool CloseHandle(IntPtr handle);

    [DllImport("user32.dll")]
    private static extern void keybd_event(byte bVk, byte bScan, uint dwFlags, UIntPtr dwExtraInfo);

    [DllImport("user32.dll")]
    private static extern short GetAsyncKeyState(int vKey);

    [DllImport("user32.dll")]
    private static extern IntPtr GetForegroundWindow();

    [DllImport("user32.dll")]
    private static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint processId);

    [DllImport("user32.dll")]
    private static extern IntPtr GetKeyboardLayout(uint idThread);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern int LCIDToLocaleName(uint locale, StringBuilder name, int nameCount, uint flags);

    [DllImport("user32.dll")]
    private static extern IntPtr SetWinEventHook(uint eventMin, uint eventMax, IntPtr hmod,
        WinEventDelegate proc, uint idProcess, uint idThread, uint flags);

    [DllImport("user32.dll")]
    private static extern bool UnhookWinEvent(IntPtr hWinEventHook);

    [DllImport("user32.dll")]
    private static extern bool IsWindowVisible(IntPtr hWnd);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern int GetClassName(IntPtr hWnd, StringBuilder className, int maxCount);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern IntPtr FindWindowEx(IntPtr parent, IntPtr childAfter, string className, string windowTitle);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern int GetWindowTextLength(IntPtr hWnd);

    [DllImport("user32.dll")]
    private static extern bool EnumWindows(EnumWindowsProc callback, IntPtr lParam);

    [DllImport("user32.dll")]
    private static extern int GetKeyboardLayoutList(int count, [Out] IntPtr[] layouts);

    [DllImport("user32.dll")]
    private static extern bool PostMessage(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam);

    [DllImport("user32.dll")]
    private static extern bool IsWindow(IntPtr hWnd);

    [DllImport("user32.dll")]
    private static extern bool IsIconic(IntPtr hWnd);

    [DllImport("user32.dll")]
    private static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);

    [DllImport("user32.dll")]
    private static extern void SwitchToThisWindow(IntPtr hWnd, bool altTab);

    [DllImport("user32.dll")]
    private static extern bool BringWindowToTop(IntPtr hWnd);

    [DllImport("user32.dll")]
    private static extern bool SetForegroundWindow(IntPtr hWnd);

    private static HookProc hookCallback;
    private static bool winDown;
    private static bool usedAsModifier;
    private static WinEventDelegate foregroundCallback;
    private static WinEventDelegate minimizeCallback;
    private static Timer layoutTimer;
    private static Timer layoutHotkeyTimer;
    private static readonly object layoutLock = new object();
    private static readonly object targetLock = new object();
    private static readonly object switchLock = new object();
    private static StreamWriter layoutOutput;
    private static string lastLayout;
    private static IntPtr lastExternalWindow = IntPtr.Zero;
    private static readonly HashSet<uint> heldModifiers = new HashSet<uint>();
    private static bool layoutChordActive;
    private static bool layoutChordInvalid;
    private static bool altF4ProtectedDown;
    private static bool winMProtectedDown;
    private static bool winDProtectedDown;
    private static bool winHomeProtectedDown;
    private static int layoutChordKind;
    private static IntPtr chordTargetWindow = IntPtr.Zero;
    private static IntPtr chordTargetBaseline = IntPtr.Zero;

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

    private static int ModifierFamily(uint vk)
    {
        if (vk == 0x10 || vk == 0xA0 || vk == 0xA1) return 1; // Shift
        if (vk == 0x11 || vk == 0xA2 || vk == 0xA3) return 2; // Ctrl
        if (vk == 0x12 || vk == 0xA4 || vk == 0xA5) return 3; // Alt
        if (vk == VK_LWIN || vk == VK_RWIN) return 4;
        return 0;
    }

    // UWP apps (Settings, Calculator, etc.) are hosted in an outer
    // ApplicationFrameWindow. Focus and Z-order belong to that frame, but the
    // keyboard layout belongs to its child Windows.UI.Core.CoreWindow thread.
    // Sending WM_INPUTLANGCHANGEREQUEST to the outer frame changes nothing:
    // the inner input thread must be used for reading and switching layouts.
    private static IntPtr InputWindow(IntPtr hwnd)
    {
        if (hwnd == IntPtr.Zero) return IntPtr.Zero;
        if (WindowClass(hwnd) == "ApplicationFrameWindow")
        {
            IntPtr core = FindWindowEx(hwnd, IntPtr.Zero, "Windows.UI.Core.CoreWindow", null);
            if (core != IntPtr.Zero) return core;
        }
        return hwnd;
    }

    private static IntPtr LayoutHandle(IntPtr hwnd)
    {
        IntPtr input = InputWindow(hwnd);
        if (input == IntPtr.Zero) return IntPtr.Zero;
        uint processId;
        uint thread = GetWindowThreadProcessId(input, out processId);
        return thread != 0 ? GetKeyboardLayout(thread) : IntPtr.Zero;
    }

    // Windows handles Alt+Shift and Ctrl+Shift as modifier-only hotkeys. When
    // a Zebar/desktop window owns the foreground, Windows toggles that helper
    // thread instead of the application the user is actually working in.
    // Remember a clean modifier-only chord so it can be applied to the last
    // real application as well. Any non-modifier key or Win/Ctrl+Alt cancels it.
    private static void TrackLayoutChord(uint vk, bool down)
    {
        int family = ModifierFamily(vk);
        if (family == 0)
        {
            if (down && layoutChordActive) layoutChordInvalid = true;
            return;
        }
        if (down)
        {
            if (!layoutChordActive)
            {
                layoutChordActive = true;
                layoutChordInvalid = false;
                layoutChordKind = 0;
                chordTargetWindow = IntPtr.Zero;
                chordTargetBaseline = IntPtr.Zero;
                heldModifiers.Clear();
            }
            if (!heldModifiers.Add(vk) || layoutChordInvalid) return;
            bool shift = false, ctrl = false, alt = false, win = false;
            foreach (uint held in heldModifiers)
            {
                switch (ModifierFamily(held))
                {
                    case 1: shift = true; break;
                    case 2: ctrl = true; break;
                    case 3: alt = true; break;
                    case 4: win = true; break;
                }
            }
            if (win || (ctrl && alt))
            {
                layoutChordInvalid = true;
                return;
            }
            int kind = (alt && shift && !ctrl) ? 1 : (ctrl && shift && !alt) ? 2 : 0;
            if (kind != 0 && layoutChordKind == 0)
            {
                IntPtr target = ResolveLayoutTarget();
                IntPtr baseline = LayoutHandle(target);
                if (target != IntPtr.Zero && baseline != IntPtr.Zero)
                {
                    layoutChordKind = kind;
                    chordTargetWindow = target;
                    chordTargetBaseline = baseline;
                    if (DebugMode) Log("layout chord kind=" + kind + " target=" + target.ToInt64());
                }
            }
            return;
        }

        if (!layoutChordActive) return;
        if (!heldModifiers.Remove(vk)) return;
        if (heldModifiers.Count != 0) return;
        bool fire = !layoutChordInvalid && layoutChordKind != 0 &&
            chordTargetWindow != IntPtr.Zero && chordTargetBaseline != IntPtr.Zero;
        layoutChordActive = false;
        layoutChordInvalid = false;
        layoutChordKind = 0;
        if (fire)
        {
            Timer timer = layoutHotkeyTimer;
            if (timer != null)
            {
                try { timer.Change(140, Timeout.Infinite); }
                catch (ObjectDisposedException) { }
            }
        }
        else
        {
            chordTargetWindow = IntPtr.Zero;
            chordTargetBaseline = IntPtr.Zero;
        }
    }

    private static void OnLayoutHotkeyTimer(object state)
    {
        try
        {
            IntPtr target = chordTargetWindow;
            IntPtr baseline = chordTargetBaseline;
            // If Windows already changed the target thread, do not toggle it a
            // second time; just publish the result. Otherwise the hotkey was
            // consumed by a non-application window and we apply it ourselves.
            if (target != IntPtr.Zero && baseline != IntPtr.Zero &&
                ResolveLayoutTarget() == target && LayoutHandle(target) == baseline)
            {
                if (DebugMode) Log("layout chord applied to external target");
                SwitchLayout();
            }
            else
            {
                PublishLayout(false);
            }
        }
        catch (Exception error)
        {
            if (DebugMode) Log("layout hotkey failed: " + error.Message);
        }
        finally
        {
            chordTargetWindow = IntPtr.Zero;
            chordTargetBaseline = IntPtr.Zero;
        }
    }

    private static string WindowClass(IntPtr hwnd)
    {
        if (hwnd == IntPtr.Zero) return "";
        StringBuilder name = new StringBuilder(128);
        GetClassName(hwnd, name, name.Capacity);
        return name.ToString();
    }

    // The Zebar bar/panels, this guard and the desktop shell are not text
    // targets. When one of them owns the foreground, language operations must
    // still apply to the last real application window.
    private static uint ParentProcessId(uint processId)
    {
        IntPtr snapshot = CreateToolhelp32Snapshot(0x2, 0);
        if (snapshot == IntPtr.Zero || snapshot == new IntPtr(-1)) return 0;
        try
        {
            PROCESSENTRY32 entry = new PROCESSENTRY32();
            entry.dwSize = (uint)Marshal.SizeOf(typeof(PROCESSENTRY32));
            if (!Process32First(snapshot, ref entry)) return 0;
            do
            {
                if (entry.th32ProcessID == processId) return entry.th32ParentProcessID;
            } while (Process32Next(snapshot, ref entry));
            return 0;
        }
        finally
        {
            CloseHandle(snapshot);
        }
    }

    // The Tauri window belongs to zebar.exe. Its WebView content and popup
    // panels can be owned by child msedgewebview2.exe processes instead, so
    // checking only the executable name of the top-level window was not enough.
    private static bool IsZebarUiProcess(uint processId)
    {
        uint current = processId;
        for (int depth = 0; depth < 4 && current != 0; depth++)
        {
            try
            {
                using (Process process = Process.GetProcessById((int)current))
                {
                    if (string.Equals(process.ProcessName, "zebar", StringComparison.OrdinalIgnoreCase)) return true;
                    if (!string.Equals(process.ProcessName, "msedgewebview2", StringComparison.OrdinalIgnoreCase)) return false;
                }
            }
            catch
            {
                return false;
            }
            uint parent = ParentProcessId(current);
            if (parent == 0 || parent == current) return false;
            current = parent;
        }
        return false;
    }

    private static bool IsZebarWindow(IntPtr hwnd)
    {
        if (hwnd == IntPtr.Zero) return false;
        uint processId;
        GetWindowThreadProcessId(hwnd, out processId);
        return processId != 0 && IsZebarUiProcess(processId);
    }

    // All real user windows are protected from minimization. Exclude shell
    // infrastructure, Komorebi border windows, our own process and invisible
    // helper windows; UWP CoreWindow is an inner child of ApplicationFrameWindow.
    private static bool IsMinimizeProtectedWindow(IntPtr hwnd)
    {
        if (hwnd == IntPtr.Zero || !IsWindowVisible(hwnd)) return false;
        if (IsZebarWindow(hwnd)) return true;
        uint processId;
        GetWindowThreadProcessId(hwnd, out processId);
        if (processId == 0 || processId == (uint)Process.GetCurrentProcess().Id) return false;
        string cls = WindowClass(hwnd);
        if (cls == "Progman" || cls == "WorkerW" || cls == "Shell_TrayWnd" ||
            cls == "Shell_SecondaryTrayWnd" || cls == "NotifyIconOverflowWindow" ||
            cls == "Windows.UI.Core.CoreWindow" || cls.StartsWith("komoborder-", StringComparison.OrdinalIgnoreCase))
            return false;
        return GetWindowTextLength(hwnd) > 0;
    }

    private static bool IsExternalTarget(IntPtr hwnd)
    {
        if (hwnd == IntPtr.Zero || !IsWindowVisible(hwnd)) return false;
        uint processId;
        GetWindowThreadProcessId(hwnd, out processId);
        if (processId == 0) return false;
        if (processId == (uint)Process.GetCurrentProcess().Id) return false;
        if (IsZebarUiProcess(processId)) return false;
        string cls = WindowClass(hwnd);
        return cls != "Progman" && cls != "WorkerW" && cls != "Shell_TrayWnd" &&
            cls != "Shell_SecondaryTrayWnd" && cls != "NotifyIconOverflowWindow" &&
            cls != "Windows.UI.Core.CoreWindow";
    }

    private static void RememberForeground(IntPtr hwnd)
    {
        if (!IsExternalTarget(hwnd)) return;
        lock (targetLock) lastExternalWindow = hwnd;
        if (DebugMode) Log("external foreground hwnd=" + hwnd.ToInt64() + " class=" + WindowClass(hwnd));
    }

    private static void InitializeLastExternalWindow()
    {
        RememberForeground(GetForegroundWindow());
        if (lastExternalWindow != IntPtr.Zero) return;
        // Z-order: the first visible non-shell application is the most
        // recently active external window even if a Zebar window has focus.
        EnumWindows(delegate(IntPtr hwnd, IntPtr lParam)
        {
            if (!IsExternalTarget(hwnd)) return true;
            if (GetWindowTextLength(hwnd) == 0) return true;
            RememberForeground(hwnd);
            return false;
        }, IntPtr.Zero);
    }

    private static IntPtr ResolveLayoutTarget()
    {
        IntPtr foreground = GetForegroundWindow();
        if (IsExternalTarget(foreground))
        {
            RememberForeground(foreground);
            return foreground;
        }
        IntPtr remembered;
        lock (targetLock) remembered = lastExternalWindow;
        if (remembered != IntPtr.Zero && IsExternalTarget(remembered)) return remembered;
        lastExternalWindow = IntPtr.Zero;
        InitializeLastExternalWindow();
        lock (targetLock) remembered = lastExternalWindow;
        // Last resort: preserve legacy behaviour if no external window exists.
        return remembered != IntPtr.Zero ? remembered : foreground;
    }

    private static string ReadCurrentLayout()
    {
        uint processId;
        IntPtr target = ResolveLayoutTarget();
        IntPtr input = InputWindow(target);
        uint thread = input != IntPtr.Zero ? GetWindowThreadProcessId(input, out processId) : 0;
        uint languageId = (uint)(GetKeyboardLayout(thread).ToInt64() & 0xFFFFL);
        if (languageId == 0) return "";
        StringBuilder name = new StringBuilder(85);
        int length = LCIDToLocaleName(languageId, name, name.Capacity, 0);
        return length > 0 ? name.ToString() : languageId.ToString("X4");
    }

    // Called by Switch-InputLanguage.ps1 (Win+Shift+I and clicking RU/EN).
    // PostMessage is asynchronous, so wait for the target thread to apply the
    // new HKL before publishing the layout.
    private static string SwitchLayout()
    {
        lock (switchLock)
        {
            IntPtr target = ResolveLayoutTarget();
            if (target == IntPtr.Zero) return "ERR no-target";
            IntPtr input = InputWindow(target);
            if (input == IntPtr.Zero) return "ERR no-input-target";
            uint processId;
            uint thread = GetWindowThreadProcessId(input, out processId);
            IntPtr current = GetKeyboardLayout(thread);
            int count = GetKeyboardLayoutList(0, null);
            if (count <= 1)
            {
                PublishLayout(false);
                return "OK " + ReadCurrentLayout();
            }
            IntPtr[] layouts = new IntPtr[count];
            GetKeyboardLayoutList(count, layouts);
            int index = Array.IndexOf(layouts, current);
            if (index < 0) index = 0;
            IntPtr next = layouts[(index + 1) % count];
            PostMessage(input, WM_INPUTLANGCHANGEREQUEST, next, IntPtr.Zero);
            DateTime deadline = DateTime.UtcNow.AddMilliseconds(800);
            while (DateTime.UtcNow < deadline)
            {
                Thread.Sleep(15);
                if (GetKeyboardLayout(thread) == next) break;
            }
            PublishLayout(false);
            if (DebugMode) Log("switch hwnd=" + target.ToInt64() + " input=" + input.ToInt64() + " -> " + ReadCurrentLayout());
            return "OK " + ReadCurrentLayout();
        }
    }

    // Topbar clicks used to start Windows PowerShell (500-800 ms) just to send
    // one tiny Komorebi/Win32 request. Zebar instead runs this executable in a
    // short-lived argument mode; the resident guard keeps owning only the pipe
    // and hooks. No extra process remains after the command finishes.
    private static int RunKomorebic(params string[] arguments)
    {
        string exe = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),
            @"komorebi\bin\komorebic.exe");
        if (!File.Exists(exe)) return 3;
        try
        {
            ProcessStartInfo start = new ProcessStartInfo(exe);
            start.UseShellExecute = false;
            start.CreateNoWindow = true;
            start.WindowStyle = ProcessWindowStyle.Hidden;
            StringBuilder commandLine = new StringBuilder();
            foreach (string argument in arguments)
            {
                if (commandLine.Length > 0) commandLine.Append(' ');
                commandLine.Append(argument);
            }
            start.Arguments = commandLine.ToString();
            using (Process child = Process.Start(start))
            {
                if (child == null) return 4;
                if (!child.WaitForExit(2500))
                {
                    try { child.Kill(); } catch { }
                    return 5;
                }
                return child.ExitCode;
            }
        }
        catch (Exception error)
        {
            if (DebugMode) Log("komorebic one-shot failed: " + error.Message);
            return 6;
        }
    }

    private static int FocusWorkspace(int workspaceIndex)
    {
        if (workspaceIndex < 0) return 2;
        return RunKomorebic("focus-workspace", workspaceIndex.ToString());
    }

    private static int FocusWindow(long hwndValue, int workspaceIndex)
    {
        IntPtr target = new IntPtr(hwndValue);
        if (target == IntPtr.Zero || !IsWindow(target) || workspaceIndex < 0) return 2;
        int switched = RunKomorebic("focus-workspace", workspaceIndex.ToString());
        if (switched != 0) return switched;
        DateTime deadline = DateTime.UtcNow.AddMilliseconds(600);
        while (true)
        {
            if (IsIconic(target)) ShowWindow(target, SW_RESTORE);
            SwitchToThisWindow(target, true);
            BringWindowToTop(target);
            SetForegroundWindow(target);
            if (GetForegroundWindow() == target) return 0;
            if (DateTime.UtcNow >= deadline) break;
            Thread.Sleep(12);
        }
        return 7;
    }

    // Win+Q/Win+W must never close the Zebar bar or one of its panels. The
    // optional hwnd is only for a read-only classification test; the hotkey
    // uses the real foreground window.
    private static int CloseFocusedWindowSafely(IntPtr target)
    {
        if (target == IntPtr.Zero) target = GetForegroundWindow();
        if (IsZebarWindow(target))
        {
            if (DebugMode) Log("protected close skipped zebar hwnd=" + target.ToInt64());
            return 0;
        }
        return RunKomorebic("close");
    }

    private static int MinimizeFocusedWindowSafely(IntPtr target)
    {
        if (target == IntPtr.Zero) target = GetForegroundWindow();
        if (DebugMode) Log("minimize denied hwnd=" + target.ToInt64());
        return 0;
    }

    private static bool SuppressGlobalMinimizeHotkey(uint vk, bool down, bool up, bool winHeld,
        ref bool suppressed, string name)
    {
        uint target = name == "Win+M" ? VK_M : name == "Win+D" ? VK_D : VK_HOME;
        if (vk != target) return false;
        if (down)
        {
            if (!winHeld)
            {
                suppressed = false;
                return false;
            }
            bool first = !suppressed;
            suppressed = true;
            if (first && DebugMode) Log("minimize hotkey suppressed: " + name);
            return true;
        }
        if (up && suppressed)
        {
            suppressed = false;
            return true;
        }
        return false;
    }

    private static int RelayGuardCommand(string command, string okPrefix)
    {
        try
        {
            using (NamedPipeClientStream pipe = new NamedPipeClientStream(".", LanguagePipeName,
                PipeDirection.InOut, PipeOptions.None))
            {
                pipe.Connect(500);
                using (StreamReader reader = new StreamReader(pipe, Encoding.UTF8, false, 256, true))
                using (StreamWriter writer = new StreamWriter(pipe, new UTF8Encoding(false), 256, true))
                {
                    writer.AutoFlush = true;
                    writer.WriteLine(command);
                    string reply = reader.ReadLine() ?? "";
                    if (DebugMode) Log("relay " + command + " -> " + reply);
                    return reply.StartsWith(okPrefix, StringComparison.Ordinal) ? 0 : 8;
                }
            }
        }
        catch (Exception error)
        {
            if (DebugMode) Log("guard relay failed: " + error.Message);
            return 9;
        }
    }

    private static int RunOneShot(string[] args)
    {
        try
        {
            if (args.Length == 1 && args[0] == "send-flow-hotkey")
            {
                return SendFlowHotkey();
            }
            if (args.Length == 2 && args[0] == "focus-workspace")
            {
                int workspaceIndex;
                if (!int.TryParse(args[1], out workspaceIndex)) return 2;
                return FocusWorkspace(workspaceIndex);
            }
            if (args.Length == 3 && args[0] == "focus-window")
            {
                long hwnd;
                int workspaceIndex;
                if (!long.TryParse(args[1], out hwnd) ||
                    !int.TryParse(args[2], out workspaceIndex)) return 2;
                return FocusWindow(hwnd, workspaceIndex);
            }
            if (args.Length == 1 && args[0] == "switch-language")
            {
                return RelayGuardCommand("switch", "OK");
            }
            if (args.Length == 1 && args[0] == "close-protected")
            {
                return CloseFocusedWindowSafely(IntPtr.Zero);
            }
            if (args.Length == 2 && args[0] == "close-protected")
            {
                long hwnd;
                if (!long.TryParse(args[1], out hwnd)) return 2;
                return CloseFocusedWindowSafely(new IntPtr(hwnd));
            }
            if (args.Length == 1 && args[0] == "minimize-protected")
            {
                return MinimizeFocusedWindowSafely(IntPtr.Zero);
            }
            if (args.Length == 2 && args[0] == "minimize-protected")
            {
                long hwnd;
                if (!long.TryParse(args[1], out hwnd)) return 2;
                return MinimizeFocusedWindowSafely(new IntPtr(hwnd));
            }
            return 2;
        }
        catch (Exception error)
        {
            if (DebugMode) Log("one-shot failed: " + error.Message);
            return 1;
        }
    }

    private static bool IsKeyDown(uint vk)
    {
        return (GetAsyncKeyState((int)vk) & 0x8000) != 0;
    }

    // whkd sees Win+Space on its key-down. Let the physical Win and Space keys
    // come up first, then emit Flow's own native Ctrl+Alt+Space combination.
    // Flow Launcher registers and handles that hotkey itself through NHotkey;
    // this helper only remaps the reserved Windows chord to it.
    private static int SendFlowHotkey()
    {
        Stopwatch wait = Stopwatch.StartNew();
        while (wait.ElapsedMilliseconds < 1000)
        {
            if (!IsKeyDown(VK_LWIN) && !IsKeyDown(VK_RWIN) && !IsKeyDown(VK_SPACE) &&
                !IsKeyDown(VK_CONTROL) && !IsKeyDown(VK_MENU))
            {
                break;
            }
            Thread.Sleep(5);
        }
        if (IsKeyDown(VK_LWIN) || IsKeyDown(VK_RWIN) || IsKeyDown(VK_SPACE) ||
            IsKeyDown(VK_CONTROL) || IsKeyDown(VK_MENU))
        {
            return 3;
        }

        UIntPtr marker = new UIntPtr(FlowHotkeyMarker);
        Thread.Sleep(12);
        keybd_event((byte)VK_CONTROL, 0, 0, marker);
        Thread.Sleep(6);
        keybd_event((byte)VK_MENU, 0, 0, marker);
        Thread.Sleep(6);
        keybd_event((byte)VK_SPACE, 0, 0, marker);
        Thread.Sleep(18);
        keybd_event((byte)VK_SPACE, 0, KEYEVENTF_KEYUP, marker);
        Thread.Sleep(6);
        keybd_event((byte)VK_MENU, 0, KEYEVENTF_KEYUP, marker);
        Thread.Sleep(6);
        keybd_event((byte)VK_CONTROL, 0, KEYEVENTF_KEYUP, marker);
        return 0;
    }

    private static void PublishLayout(bool force)
    {
        try
        {
            string layout = ReadCurrentLayout();
            if (layout.Length == 0) return;
            lock (layoutLock)
            {
                if (!force && string.Equals(layout, lastLayout, StringComparison.OrdinalIgnoreCase)) return;
                lastLayout = layout;
                if (layoutOutput != null)
                {
                    layoutOutput.Write("LAYOUT " + layout + "\n");
                    layoutOutput.Flush();
                }
            }
            if (DebugMode) Log("layout " + layout);
        }
        catch (Exception error)
        {
            if (DebugMode) Log("layout check failed: " + error.Message);
        }
    }

    private static void PublishControl(string line)
    {
        try
        {
            lock (layoutLock)
            {
                if (layoutOutput == null) return;
                layoutOutput.Write(line + "\n");
                layoutOutput.Flush();
            }
        }
        catch (Exception error)
        {
            if (DebugMode) Log("control publish failed: " + error.Message);
        }
    }

    // The timer is one-shot. It is armed only in response to real input or a
    // foreground-window event and is never a periodic poll.
    private static void ScheduleLayoutCheck(int delayMs)
    {
        Timer timer = layoutTimer;
        if (timer == null) return;
        try { timer.Change(delayMs, Timeout.Infinite); }
        catch (ObjectDisposedException) { }
    }

    private static void OnLayoutTimer(object state)
    {
        PublishLayout(false);
    }

    private static void OnForegroundChanged(IntPtr hWinEventHook, uint eventType, IntPtr hwnd,
        int idObject, int idChild, uint dwEventThread, uint dwmsEventTime)
    {
        RememberForeground(hwnd);
        if (hwnd != IntPtr.Zero) PublishControl("FOCUS " + hwnd.ToInt64());
        // Let the newly activated window finish its layout setup, then read it.
        ScheduleLayoutCheck(80);
    }

    private static void RestoreAndRefocusWindow(IntPtr hwnd)
    {
        DateTime deadline = DateTime.UtcNow.AddMilliseconds(800);
        DateTime stableSince = DateTime.MinValue;
        bool first = true;
        while (DateTime.UtcNow < deadline && IsWindow(hwnd))
        {
            bool foreground = GetForegroundWindow() == hwnd;
            if (first || !foreground || IsIconic(hwnd))
            {
                // SW_RESTORE on a maximized-but-not-iconic window would also undo
                // its maximized state, so use SW_SHOW while it is not minimized.
                ShowWindow(hwnd, IsIconic(hwnd) ? SW_RESTORE : SW_SHOW);
                SwitchToThisWindow(hwnd, true);
                BringWindowToTop(hwnd);
                SetForegroundWindow(hwnd);
                stableSince = DateTime.MinValue;
            }
            else
            {
                if (stableSince == DateTime.MinValue) stableSince = DateTime.UtcNow;
                else if ((DateTime.UtcNow - stableSince).TotalMilliseconds >= 180) break;
            }
            first = false;
            Thread.Sleep(15);
        }
        if (DebugMode) Log("minimize undone; foreground=" + GetForegroundWindow().ToInt64() + " target=" + hwnd.ToInt64());
    }

    private static void OnMinimizeStart(IntPtr hWinEventHook, uint eventType, IntPtr hwnd,
        int idObject, int idChild, uint dwEventThread, uint dwmsEventTime)
    {
        if (!IsMinimizeProtectedWindow(hwnd)) return;
        RestoreAndRefocusWindow(hwnd);
    }

    private static void OnPowerModeChanged(object sender, PowerModeChangedEventArgs e)
    {
        if (e.Mode != PowerModes.Resume) return;
        PublishControl("RESUME");
        if (DebugMode) Log("power resumed");
    }

    // Local request/response endpoint for Switch-InputLanguage.ps1. Keeping
    // target selection inside this process means clicks on the bar, clicks on
    // the desktop and Alt+Tab all switch the same last real application.
    private static void PipeServerLoop()
    {
        while (true)
        {
            try
            {
                using (NamedPipeServerStream pipe = new NamedPipeServerStream(
                    LanguagePipeName, PipeDirection.InOut, 1, PipeTransmissionMode.Byte, PipeOptions.None))
                {
                    pipe.WaitForConnection();
                    using (StreamReader reader = new StreamReader(pipe, Encoding.UTF8, false, 256, true))
                    using (StreamWriter writer = new StreamWriter(pipe, new UTF8Encoding(false), 256, true))
                    {
                        writer.AutoFlush = true;
                        string command = reader.ReadLine();
                        if (command == "switch")
                        {
                            writer.WriteLine(SwitchLayout());
                        }
                        else if (command == "layout")
                        {
                            PublishLayout(true);
                            writer.WriteLine("OK " + ReadCurrentLayout());
                        }
                        else
                        {
                            writer.WriteLine("ERR unknown-command");
                        }
                    }
                    pipe.Disconnect();
                }
            }
            catch (Exception error)
            {
                if (DebugMode) Log("language pipe error: " + error.Message);
                Thread.Sleep(100);
            }
        }
    }

    // Zebar owns our stdin/stdout pipes. "refresh" asks for an immediate
    // snapshot; EOF means Zebar exited, so this process must not stay orphaned.
    private static void ReadCommands()
    {
        try
        {
            string line;
            while ((line = Console.In.ReadLine()) != null)
            {
                string command = line.Trim();
                if (command == "refresh" || command == "layout")
                {
                    PublishLayout(true);
                }
            }
        }
        catch
        {
        }
        Thread.Sleep(20);
        Environment.Exit(0);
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
            bool synthetic = data.vkCode == VK_MASK || data.dwExtraInfo.ToUInt64() == ReleaseMarker;
            if (!synthetic)
            {
                bool winHeld = winDown ||
                    (GetAsyncKeyState((int)VK_LWIN) & 0x8000) != 0 ||
                    (GetAsyncKeyState((int)VK_RWIN) & 0x8000) != 0;
                if (SuppressGlobalMinimizeHotkey(data.vkCode, down, up, winHeld, ref winMProtectedDown, "Win+M") ||
                    SuppressGlobalMinimizeHotkey(data.vkCode, down, up, winHeld, ref winDProtectedDown, "Win+D") ||
                    SuppressGlobalMinimizeHotkey(data.vkCode, down, up, winHeld, ref winHomeProtectedDown, "Win+Home"))
                    return new IntPtr(1);
            }
            if (!synthetic && data.vkCode == VK_F4)
            {
                if (down)
                {
                    bool altHeld = (GetAsyncKeyState((int)VK_MENU) & 0x8000) != 0;
                    if (!altHeld)
                    {
                        foreach (uint held in heldModifiers)
                        {
                            if (ModifierFamily(held) == 3) { altHeld = true; break; }
                        }
                    }
                    if (!altHeld)
                    {
                        altF4ProtectedDown = false;
                    }
                    else
                    {
                        IntPtr foreground = GetForegroundWindow();
                        if (IsZebarWindow(foreground))
                        {
                            bool first = !altF4ProtectedDown;
                            altF4ProtectedDown = true;
                            if (first && DebugMode) Log("protected Alt+F4 skipped zebar hwnd=" + foreground.ToInt64());
                            return new IntPtr(1);
                        }
                        altF4ProtectedDown = false;
                    }
                }
                else if (up && altF4ProtectedDown)
                {
                    altF4ProtectedDown = false;
                    return new IntPtr(1);
                }
            }
            if (!synthetic)
            {
                TrackLayoutChord(data.vkCode, down);
                // Any real key can be part of a layout-switch gesture. Only
                // query the layout shortly after the latest event; idle means
                // this timer is not armed at all.
                ScheduleLayoutCheck(70);
            }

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

    private static void Main(string[] args)
    {
        if (args != null && args.Length > 0)
        {
            Environment.ExitCode = RunOneShot(args);
            return;
        }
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
            layoutTimer = new Timer(OnLayoutTimer, null, Timeout.Infinite, Timeout.Infinite);
            layoutHotkeyTimer = new Timer(OnLayoutHotkeyTimer, null, Timeout.Infinite, Timeout.Infinite);
            foregroundCallback = new WinEventDelegate(OnForegroundChanged);
            IntPtr foregroundHook = SetWinEventHook(EVENT_SYSTEM_FOREGROUND, EVENT_SYSTEM_FOREGROUND,
                IntPtr.Zero, foregroundCallback, 0, 0, WINEVENT_OUTOFCONTEXT | WINEVENT_SKIPOWNPROCESS);
            minimizeCallback = new WinEventDelegate(OnMinimizeStart);
            IntPtr minimizeHook = SetWinEventHook(EVENT_SYSTEM_MINIMIZESTART, EVENT_SYSTEM_MINIMIZESTART,
                IntPtr.Zero, minimizeCallback, 0, 0, WINEVENT_OUTOFCONTEXT | WINEVENT_SKIPOWNPROCESS);
            InitializeLastExternalWindow();
            try
            {
                layoutOutput = new StreamWriter(Console.OpenStandardOutput(), new UTF8Encoding(false));
                layoutOutput.AutoFlush = true;
            }
            catch
            {
                layoutOutput = null;
            }
            SystemEvents.PowerModeChanged += OnPowerModeChanged;
            Thread commandThread = new Thread(ReadCommands);
            commandThread.IsBackground = true;
            commandThread.Start();
            Thread pipeThread = new Thread(PipeServerLoop);
            pipeThread.IsBackground = true;
            pipeThread.Start();
            Log("Win-key Start-menu guard started");
            try
            {
                ScheduleLayoutCheck(250);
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
                if (foregroundHook != IntPtr.Zero) UnhookWinEvent(foregroundHook);
                if (minimizeHook != IntPtr.Zero) UnhookWinEvent(minimizeHook);
                if (layoutTimer != null) layoutTimer.Dispose();
                if (layoutHotkeyTimer != null) layoutHotkeyTimer.Dispose();
                SystemEvents.PowerModeChanged -= OnPowerModeChanged;
            }
        }
    }
}
