# Show Flow Launcher from whkd's Super+Space binding.
# Flow is a single-instance WPF app: launching its Squirrel stub again asks the
# running instance to show its window. Flow may still be initializing at login,
# so retry until its main window is actually visible.
param([switch]$CheckOnly)

$ErrorActionPreference = 'Stop'

if (-not ('FlowLauncherActivation.WindowProbe' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Text;
using System.Runtime.InteropServices;

namespace FlowLauncherActivation {
    public static class WindowProbe {
        private delegate bool EnumProc(IntPtr hWnd, IntPtr lParam);
        [DllImport("user32.dll")]
        private static extern bool EnumWindows(EnumProc callback, IntPtr lParam);
        [DllImport("user32.dll")]
        private static extern bool IsWindowVisible(IntPtr hWnd);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        private static extern int GetClassName(IntPtr hWnd, StringBuilder className, int maxCount);
        [DllImport("user32.dll")]
        private static extern bool GetWindowRect(IntPtr hWnd, out RECT rect);
        private struct RECT { public int Left, Top, Right, Bottom; }

        public static bool IsVisible() {
            bool found = false;
            EnumWindows((hWnd, lParam) => {
                if (!IsWindowVisible(hWnd)) return true;
                var cls = new StringBuilder(256);
                GetClassName(hWnd, cls, cls.Capacity);
                if (!cls.ToString().StartsWith("HwndWrapper[Flow.Launcher;", StringComparison.Ordinal)) return true;
                RECT rect;
                GetWindowRect(hWnd, out rect);
                if (rect.Right - rect.Left >= 300 && rect.Bottom - rect.Top >= 60) {
                    found = true;
                    return false;
                }
                return true;
            }, IntPtr.Zero);
            return found;
        }
    }
}
'@
}

if ($CheckOnly) {
    return [FlowLauncherActivation.WindowProbe]::IsVisible()
}

$flow = '{{USER_HOME}}\AppData\Local\FlowLauncher\Flow.Launcher.exe'
$flowDir = Split-Path -Parent $flow

try {
    if ([FlowLauncherActivation.WindowProbe]::IsVisible()) { return }

    if (-not (Get-Process -Name 'Flow.Launcher' -ErrorAction SilentlyContinue)) {
        Start-Process -FilePath $flow -WorkingDirectory $flowDir
        $deadline = (Get-Date).AddSeconds(12)
        do {
            Start-Sleep -Milliseconds 300
        } while (-not (Get-Process -Name 'Flow.Launcher' -ErrorAction SilentlyContinue) -and (Get-Date) -lt $deadline)
        Start-Sleep -Milliseconds 2500
    }

    for ($attempt = 0; $attempt -lt 12 -and -not [FlowLauncherActivation.WindowProbe]::IsVisible(); $attempt++) {
        Start-Process -FilePath $flow -WorkingDirectory $flowDir
        Start-Sleep -Milliseconds 700
    }
}
catch {
    # Do not take whkd's persistent shell down if something goes wrong.
    Write-Error $_
}
