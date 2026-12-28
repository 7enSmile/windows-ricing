# Cycle the foreground window's keyboard layout, like Omarchy's Super+I.
# Windows normally does this with Win+Space; that chord is used for the launcher.
$ErrorActionPreference = 'Stop'

# Preferred path: WinKeyGuard owns target selection and performs the switch.
# This works even when the foreground belongs to the Zebar bar, the desktop or
# no application window at all: the guard applies it to the last real app.
try {
    $pipe = [System.IO.Pipes.NamedPipeClientStream]::new('.', 'KomorebiInputLanguage', [System.IO.Pipes.PipeDirection]::InOut)
    try {
        $pipe.Connect(300)
        $writer = [System.IO.StreamWriter]::new($pipe, [System.Text.UTF8Encoding]::new($false), 256, $true)
        $reader = [System.IO.StreamReader]::new($pipe, [System.Text.UTF8Encoding]::new($false), $false, 256, $true)
        $writer.AutoFlush = $true
        $writer.WriteLine('switch')
        $reply = $reader.ReadLine()
        if ($reply -and $reply.StartsWith('OK')) { return }
    }
    finally {
        if ($pipe) { $pipe.Dispose() }
    }
}
catch { }

# Fallback when the guard is unavailable (for example during recovery).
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

    # PostMessage is asynchronous. Wait briefly for the target window to apply
    # the new HKL before returning to the fallback caller.
    $wait = [Diagnostics.Stopwatch]::StartNew()
    while ($wait.ElapsedMilliseconds -lt 500) {
        Start-Sleep -Milliseconds 15
        if ([KomorebiOmarchy.NativeInput]::GetKeyboardLayout($thread) -eq $next) { break }
    }
}
catch {
    Write-Error $_
}
