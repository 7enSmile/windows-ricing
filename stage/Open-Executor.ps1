# Show Executor from whkd's Win+Space binding.
# Executor starts silently at logon (-s) and owns the registerable Alt+Space
# hotkey. Windows reserves Win+Space, so whkd keeps that gesture and invokes
# this helper, which wakes the warm instance through Executor's own hotkey.
param([switch]$CheckOnly)

$ErrorActionPreference = 'Stop'
$executor = Join-Path $env:ProgramFiles 'Executor\Executor.exe'

if (-not ('KomorebiOmarchy.ExecutorWindow' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;

namespace KomorebiOmarchy {
    public static class ExecutorWindow {
        private delegate bool EnumProc(IntPtr hWnd, IntPtr lParam);
        [DllImport("user32.dll")] private static extern bool EnumWindows(EnumProc callback, IntPtr lParam);
        [DllImport("user32.dll")] private static extern bool IsWindowVisible(IntPtr hWnd);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetClassName(IntPtr hWnd, StringBuilder className, int maxCount);
        [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint processId);
        [DllImport("user32.dll")] private static extern void keybd_event(byte bVk, byte bScan, uint dwFlags, UIntPtr dwExtraInfo);

        public static bool IsVisible() {
            uint ownPid = 0;
            try { ownPid = (uint)System.Diagnostics.Process.GetCurrentProcess().Id; } catch { }
            bool found = false;
            EnumWindows((hWnd, lParam) => {
                if (!IsWindowVisible(hWnd)) return true;
                var cls = new StringBuilder(128);
                GetClassName(hWnd, cls, cls.Capacity);
                if (cls.ToString() != "TMainForm") return true;
                uint pid;
                GetWindowThreadProcessId(hWnd, out pid);
                try {
                    if (!string.Equals(System.Diagnostics.Process.GetProcessById((int)pid).ProcessName, "Executor", StringComparison.OrdinalIgnoreCase)) return true;
                } catch { return true; }
                found = true;
                return false;
            }, IntPtr.Zero);
            return found;
        }

        public static void ToggleWithRegisteredHotkey() {
            // Executor registers Alt+Space. Synthetic events are only sent when
            // the user invokes our Win+Space binding (or a cold helper start).
            keybd_event(0x12, 0, 0, UIntPtr.Zero);
            keybd_event(0x20, 0, 0, UIntPtr.Zero);
            keybd_event(0x20, 0, 2, UIntPtr.Zero);
            keybd_event(0x12, 0, 2, UIntPtr.Zero);
        }
    }
}
'@
}

if ($CheckOnly) {
    return [KomorebiOmarchy.ExecutorWindow]::IsVisible()
}

try {
    if ([KomorebiOmarchy.ExecutorWindow]::IsVisible()) { return }

    if (-not (Get-Process -Name 'Executor' -ErrorAction SilentlyContinue)) {
        if (-not (Test-Path -LiteralPath $executor -PathType Leaf)) {
            throw 'Executor is not installed.'
        }
        Start-Process -FilePath $executor -ArgumentList '-s' -WorkingDirectory (Split-Path -Parent $executor) -WindowStyle Hidden
        $spawnDeadline = (Get-Date).AddSeconds(8)
        do {
            Start-Sleep -Milliseconds 100
        } while (-not (Get-Process -Name 'Executor' -ErrorAction SilentlyContinue) -and (Get-Date) -lt $spawnDeadline)
        # Let the new instance create its hidden TMainForm and register Alt+Space.
        Start-Sleep -Milliseconds 450
    }

    for ($attempt = 0; $attempt -lt 4 -and -not [KomorebiOmarchy.ExecutorWindow]::IsVisible(); $attempt++) {
        [KomorebiOmarchy.ExecutorWindow]::ToggleWithRegisteredHotkey()
        for ($poll = 0; $poll -lt 12 -and -not [KomorebiOmarchy.ExecutorWindow]::IsVisible(); $poll++) {
            Start-Sleep -Milliseconds 50
        }
        if (-not [KomorebiOmarchy.ExecutorWindow]::IsVisible()) { Start-Sleep -Milliseconds 180 }
    }
}
catch {
    # Do not take whkd's persistent shell down if something goes wrong.
    Write-Error $_
}
