# Cycle the foreground window's keyboard layout, like Omarchy's Super+I.
# Windows normally does this with Win+Space; that chord is used for the launcher.
$ErrorActionPreference = 'Stop'

try {
    if (-not ('KomorebiOmarchy.NativeInput' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

namespace KomorebiOmarchy {
    public static class NativeInput {
        [DllImport("user32.dll")]
        public static extern IntPtr GetForegroundWindow();

        [DllImport("user32.dll")]
        public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint processId);

        [DllImport("user32.dll")]
        public static extern IntPtr GetKeyboardLayout(uint threadId);

        [DllImport("user32.dll")]
        public static extern int GetKeyboardLayoutList(int count, [Out] IntPtr[] layouts);

        [DllImport("user32.dll", SetLastError = true)]
        public static extern bool PostMessage(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam);
    }
}
'@
    }

    $window = [KomorebiOmarchy.NativeInput]::GetForegroundWindow()
    if ($window -eq [IntPtr]::Zero) { exit 0 }

    [uint32]$processId = 0
    $thread = [KomorebiOmarchy.NativeInput]::GetWindowThreadProcessId($window, [ref]$processId)
    $current = [KomorebiOmarchy.NativeInput]::GetKeyboardLayout($thread)

    $count = [KomorebiOmarchy.NativeInput]::GetKeyboardLayoutList(0, $null)
    if ($count -le 1) { exit 0 }

    $layouts = New-Object IntPtr[] $count
    [void][KomorebiOmarchy.NativeInput]::GetKeyboardLayoutList($count, $layouts)

    $index = [Array]::IndexOf($layouts, $current)
    if ($index -lt 0) { $index = 0 }
    $next = $layouts[($index + 1) % $count]

    # WM_INPUTLANGCHANGEREQUEST = 0x0050; wParam is the target HKL, lParam must be 0.
    [void][KomorebiOmarchy.NativeInput]::PostMessage($window, 0x0050, $next, [IntPtr]::Zero)
}
catch {
    Write-Error $_
}
