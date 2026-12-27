// Windowless logon host for Start-Omarchy.ps1.
//
// The scheduled task used to start Windows PowerShell directly. On Windows 11
// with Windows Terminal as the default terminal, that created an off-screen
// Windows Terminal process which stayed alive after the hidden PowerShell
// script had already exited. This executable is a GUI-subsystem (WinExe)
// process with no console of its own. It runs Windows PowerShell with
// CREATE_NO_WINDOW, waits for it and returns its exit code. Consequently the
// task creates neither a visible console window nor a lingering terminal.
using System;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;

static class OmarchyLauncherHost
{
    [DllImport("gdi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern int AddFontResourceW(string fileName);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern IntPtr SendMessageTimeoutW(
        IntPtr hWnd, uint msg, UIntPtr wParam, IntPtr lParam, uint flags, uint timeout, out UIntPtr result);

    private static string LogPath
    {
        get { return Path.Combine(Path.GetTempPath(), "komorebi-omarchy-launcher-host.log"); }
    }

    private static void Log(string message)
    {
        try
        {
            FileInfo info = new FileInfo(LogPath);
            if (info.Exists && info.Length > 131072)
            {
                info.Delete();
            }
            File.AppendAllText(
                LogPath,
                DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss.fff") + " " + message + "\r\n",
                Encoding.ASCII);
        }
        catch
        {
        }
    }

    // HKCU font registration alone was not restored by Windows at logon on
    // this machine. Load the bundled Nerd Font faces into the interactive
    // session explicitly before Flow Launcher and Zebar are started, so both
    // WPF and WebView2 see them on every logon.
    private static void LoadBundledFonts()
    {
        try
        {
            string packDir = Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.UserProfile),
                @".glzr\zebar\komorebi-omarchy");
            string[] fontNames = { "JetBrainsMonoNerdFont-Regular.ttf", "JetBrainsMonoNerdFont-Bold.ttf" };
            bool loadedAny = false;
            foreach (string fontName in fontNames)
            {
                string fontPath = Path.Combine(packDir, fontName);
                if (!File.Exists(fontPath))
                {
                    Log("font missing: " + fontPath);
                    continue;
                }
                int faces = AddFontResourceW(fontPath);
                if (faces > 0)
                {
                    loadedAny = true;
                }
                Log("font loaded: " + fontName + "; faces=" + faces + "; win32Error=" + Marshal.GetLastWin32Error());
            }
            if (loadedAny)
            {
                UIntPtr result;
                SendMessageTimeoutW(new IntPtr(0xffff), 0x001d, UIntPtr.Zero, IntPtr.Zero, 2, 1000, out result);
            }
        }
        catch (Exception error)
        {
            Log("font load exception: " + error.Message);
        }
    }

    [STAThread]
    private static int Main(string[] args)
    {
        try
        {
            LoadBundledFonts();
            string baseDir = Path.GetDirectoryName(Process.GetCurrentProcess().MainModule.FileName);
            if (string.IsNullOrEmpty(baseDir))
            {
                baseDir = AppDomain.CurrentDomain.BaseDirectory.TrimEnd('\\');
            }
            string script = Path.Combine(baseDir, "Start-Omarchy.ps1");
            string windowsPowerShell = Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.Windows),
                @"System32\WindowsPowerShell\v1.0\powershell.exe");

            if (!File.Exists(script) || !File.Exists(windowsPowerShell))
            {
                Log("launcher host error: missing script or Windows PowerShell; script=" + script +
                    "; powershell=" + windowsPowerShell);
                return 2;
            }

            ProcessStartInfo start = new ProcessStartInfo();
            start.FileName = windowsPowerShell;
            start.Arguments = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File \"" + script + "\"";
            start.WorkingDirectory = baseDir;
            start.UseShellExecute = false;
            start.CreateNoWindow = true;
            start.WindowStyle = ProcessWindowStyle.Hidden;
            start.RedirectStandardInput = false;
            start.RedirectStandardOutput = false;
            start.RedirectStandardError = false;

            Log("launcher host started; powershell=" + windowsPowerShell);
            using (Process child = Process.Start(start))
            {
                if (child == null)
                {
                    Log("launcher host error: Process.Start returned null");
                    return 3;
                }
                child.WaitForExit();
                Log("launcher host finished; powershellExitCode=" + child.ExitCode);
                return child.ExitCode;
            }
        }
        catch (Exception error)
        {
            Log("launcher host exception: " + error.Message);
            return 1;
        }
    }
}
