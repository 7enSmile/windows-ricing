# Logon launcher for the Komorebi Omarchy desktop.
# Compatible with Windows PowerShell 5.1; the file is intentionally ASCII-only.
# The scheduled task runs Komorebi-Omarchy-Launcher.exe, a windowless WinExe
# host that starts this script with CREATE_NO_WINDOW. Do not register
# powershell.exe as the task action directly: Windows Terminal would keep an
# off-screen console process alive after this script exits.
$ErrorActionPreference = 'SilentlyContinue'
$homeDir = $env:USERPROFILE.TrimEnd('\')
$configDir = Join-Path $homeDir '.config\komorebi-omarchy'
$zebarDir = Join-Path $homeDir '.glzr\zebar'
$log = Join-Path $env:TEMP 'komorebi-omarchy-startup.log'

if ((Test-Path -LiteralPath $log) -and (Get-Item -LiteralPath $log).Length -gt 131072) {
    Remove-Item -LiteralPath $log -Force -ErrorAction SilentlyContinue
}

function Write-StartupLog([string]$Message) {
    try {
        Add-Content -LiteralPath $log -Encoding Ascii -Value ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff') + ' ' + $Message)
    } catch { }
}

$mutex = $null
$ownsMutex = $false
try {
    $mutex = New-Object System.Threading.Mutex($false, 'Local\KomorebiOmarchyLogonLauncher')
    try {
        $ownsMutex = $mutex.WaitOne(0)
    } catch [System.Threading.AbandonedMutexException] {
        $ownsMutex = $true
    }
    if (-not $ownsMutex) {
        exit 0
    }

    Write-StartupLog 'launcher started'
    $env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User')
    $flow = Join-Path $env:LOCALAPPDATA 'FlowLauncher\Flow.Launcher.exe'
    $zebar = Join-Path $env:ProgramFiles 'glzr.io\Zebar\zebar.exe'
    $komorebic = Join-Path $env:ProgramFiles 'komorebi\bin\komorebic.exe'
    $noMax = Join-Path $configDir 'Komorebi-NoTitlebarMaximize.exe'
    $workArea = Join-Path $configDir 'Komorebi-WorkAreaGuard.exe'
    $winKey = Join-Path $configDir 'Komorebi-WinKeyGuard.exe'

    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class OmarchyShellProbe {
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern IntPtr FindWindow(string className, string windowTitle);
}
'@ -ErrorAction SilentlyContinue

    $startedWaiting = Get-Date
    $deadline = $startedWaiting.AddSeconds(75)
    $trayReady = $false
    while ((Get-Date) -lt $deadline) {
        if (((Get-Process -Name explorer -ErrorAction SilentlyContinue) -ne $null) -and
            ([OmarchyShellProbe]::FindWindow('Shell_TrayWnd', $null) -ne [IntPtr]::Zero)) {
            $trayReady = $true
            break
        }
        Start-Sleep -Milliseconds 250
    }
    $waited = [Math]::Round(((Get-Date) - $startedWaiting).TotalSeconds, 1)
    Write-StartupLog ('shell probe: trayReady=' + $trayReady + ' waited=' + $waited + 's')

    if (-not (Get-Process -Name 'Komorebi-NoTitlebarMaximize' -ErrorAction SilentlyContinue)) {
        if (Test-Path -LiteralPath $noMax) {
            Start-Process -FilePath $noMax -WindowStyle Hidden
            Write-StartupLog 'titlebar maximize guard start requested'
        } else {
            Write-StartupLog ('titlebar maximize guard missing: ' + $noMax)
        }
    } else {
        Write-StartupLog 'titlebar maximize guard already running'
    }

    if (-not (Get-Process -Name 'Flow.Launcher' -ErrorAction SilentlyContinue)) {
        if (Test-Path -LiteralPath $flow) {
            Start-Process -FilePath $flow -WorkingDirectory (Split-Path -Parent $flow) -WindowStyle Hidden
            Write-StartupLog 'Flow Launcher start requested'
        } else {
            Write-StartupLog ('Flow Launcher missing: ' + $flow)
        }
    } else {
        Write-StartupLog 'Flow Launcher already running'
    }

    if (-not (Get-Process -Name komorebi -ErrorAction SilentlyContinue)) {
        if (Test-Path -LiteralPath $komorebic) {
            Start-Process -FilePath $komorebic -ArgumentList 'start --whkd' -WindowStyle Hidden
            Write-StartupLog 'komorebic start --whkd requested'
        } else {
            Write-StartupLog ('komorebic missing: ' + $komorebic)
        }
    } else {
        Write-StartupLog 'Komorebi already running'
    }

    if (-not (Get-Process -Name 'Komorebi-WorkAreaGuard' -ErrorAction SilentlyContinue)) {
        if (Test-Path -LiteralPath $workArea) {
            Start-Process -FilePath $workArea -WindowStyle Hidden
            Write-StartupLog 'work-area guard start requested'
        } else {
            Write-StartupLog ('work-area guard missing: ' + $workArea)
        }
    } else {
        Write-StartupLog 'work-area guard already running'
    }

    if (-not (Get-Process -Name 'Komorebi-WinKeyGuard' -ErrorAction SilentlyContinue)) {
        if (Test-Path -LiteralPath $winKey) {
            Start-Process -FilePath $winKey -WindowStyle Hidden
            Write-StartupLog 'Win-key guard start requested'
        } else {
            Write-StartupLog ('Win-key guard missing: ' + $winKey)
        }
    } else {
        Write-StartupLog 'Win-key guard already running'
    }

    # Give Flow Launcher and the shell tray a moment to come up before Zebar
    # enumerates tray icons. The topbar also has a systray watchdog.
    Start-Sleep -Milliseconds 3500
    if (-not (Get-Process -Name zebar -ErrorAction SilentlyContinue)) {
        if (Test-Path -LiteralPath $zebar) {
            $arguments = 'startup --config-dir "' + $zebarDir + '"'
            Start-Process -FilePath $zebar -ArgumentList $arguments -WorkingDirectory $zebarDir -WindowStyle Hidden
            Write-StartupLog 'Zebar start requested'
        } else {
            Write-StartupLog ('Zebar missing: ' + $zebar)
        }
    } else {
        Write-StartupLog 'Zebar already running'
    }

    Start-Sleep -Seconds 5
    $flowUp = [bool](Get-Process -Name 'Flow.Launcher' -ErrorAction SilentlyContinue)
    $komorebiUp = [bool](Get-Process -Name komorebi -ErrorAction SilentlyContinue)
    $whkdUp = [bool](Get-Process -Name whkd -ErrorAction SilentlyContinue)
    $zebarUp = [bool](Get-Process -Name zebar -ErrorAction SilentlyContinue)
    $guardUp = [bool](Get-Process -Name 'Komorebi-NoTitlebarMaximize' -ErrorAction SilentlyContinue)
    $workAreaUp = [bool](Get-Process -Name 'Komorebi-WorkAreaGuard' -ErrorAction SilentlyContinue)
    $winKeyUp = [bool](Get-Process -Name 'Komorebi-WinKeyGuard' -ErrorAction SilentlyContinue)
    Write-StartupLog ('status flow=' + $flowUp + ' komorebi=' + $komorebiUp + ' whkd=' + $whkdUp + ' zebar=' + $zebarUp + ' guard=' + $guardUp + ' workarea=' + $workAreaUp + ' winkey=' + $winKeyUp)
} catch {
    Write-StartupLog ('launcher error: ' + $_.Exception.Message)
} finally {
    if ($mutex -ne $null) {
        if ($ownsMutex) {
            try { $mutex.ReleaseMutex() } catch { }
        }
        try { $mutex.Dispose() } catch { }
    }
}
