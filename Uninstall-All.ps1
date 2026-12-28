#Requires -Version 7.0
<#
    Full uninstall of the Komorebi + Omarchy-style desktop setup created by Install-All.ps1.
    Removes only files owned by this setup, restores backups of pre-existing configs,
    stops the processes and removes the four WinGet packages.
        pwsh -NoProfile -ExecutionPolicy Bypass -File .\Uninstall-All.ps1
    Use -KeepPackages to remove configs/autostart only.
#>
[CmdletBinding()]
param(
    [switch]$KeepPackages
)

$ErrorActionPreference = 'Continue'
$Root = $PSScriptRoot
$HomeDir = $env:USERPROFILE.TrimEnd('\')
$ConfigDir = Join-Path $HomeDir '.config\komorebi-omarchy'
$WhkdConfig = Join-Path $HomeDir '.config\whkdrc'
$ZebarDir = Join-Path $HomeDir '.glzr\zebar'
$PackDest = Join-Path $ZebarDir 'komorebi-omarchy'
$ZebarSettings = Join-Path $ZebarDir 'settings.json'
$Startup = [Environment]::GetFolderPath('Startup')
$TaskName = 'Komorebi Omarchy'
$BackupRoot = Join-Path $ConfigDir 'backup-before-install'
$ZebarBackupDir = Join-Path $ConfigDir 'backup-zebar'
$ZebarBackupFile = Join-Path $ZebarBackupDir 'settings-before-komorebi-topbar.json'
$ZebarAbsentMarker = Join-Path $ZebarBackupDir 'settings-absent.flag'
$FlowSettingsDir = Join-Path $env:APPDATA 'FlowLauncher\Settings'
$FlowSettings = Join-Path $FlowSettingsDir 'Settings.json'
$FlowThemesDir = Join-Path $env:APPDATA 'FlowLauncher\Themes'
$FlowThemeName = 'Komorebi Omarchy'
$FlowThemeDest = Join-Path $FlowThemesDir 'Komorebi Omarchy.xaml'
$Komorebic = Join-Path $env:ProgramFiles 'komorebi\bin\komorebic.exe'
$Failures = New-Object System.Collections.Generic.List[string]
$Shell = New-Object -ComObject WScript.Shell

function Write-Step([string]$Message) {
    Write-Host "`n== $Message ==" -ForegroundColor Cyan
}

function Update-ProcessPath {
    $machine = [Environment]::GetEnvironmentVariable('Path', 'Machine')
    $user = [Environment]::GetEnvironmentVariable('Path', 'User')
    $env:Path = ($machine, $user -join ';')
}

function Remove-PathSafe([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) { return }
    try {
        Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction Stop
        Write-Host "  удалено: $Path"
    } catch {
        $Failures.Add("Не удалось удалить $Path : $($_.Exception.Message)")
    }
}

function Restore-Or-Remove([string]$Backup, [string]$Target, [string]$Label) {
    if (Test-Path -LiteralPath $Backup -PathType Leaf) {
        try {
            Copy-Item -LiteralPath $Backup -Destination $Target -Force -ErrorAction Stop
            Write-Host "  восстановлен прежний $Label"
        } catch {
            $Failures.Add("Не удалось восстановить $Target : $($_.Exception.Message)")
        }
    } elseif (Test-Path -LiteralPath $Target) {
        Remove-PathSafe $Target
    }
}

function Remove-OwnedShortcut([string]$Path, [string[]]$TargetLeafPattern, [string]$Label) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return }
    try {
        $shortcut = $Shell.CreateShortcut($Path)
        $leaf = [IO.Path]::GetFileName([string]$shortcut.TargetPath)
        $owned = $false
        foreach ($pattern in $TargetLeafPattern) {
            if ($leaf -like $pattern) { $owned = $true }
        }
        if ($owned) {
            Remove-Item -LiteralPath $Path -Force -ErrorAction Stop
            Write-Host "  удалён ярлык автозапуска: $Label"
        } else {
            Write-Warning "Ярлык $Path указывает на '$leaf' и не удалён: он не принадлежит этой установке."
        }
    } catch {
        $Failures.Add("Не удалось проверить/удалить ярлык $Path : $($_.Exception.Message)")
    }
}

function Test-WingetInstalled([string]$Id) {
    $text = (& winget list --id $Id --exact --disable-interactivity 2>$null | Out-String)
    return $text -match [regex]::Escape($Id)
}

# Removing the machine-wide MSI packages requires an elevated token. Restart
# this script in an elevated PowerShell window (UAC) before changing anything.
if (-not $KeepPackages) {
    $principal = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        Write-Host 'Для удаления MSI-пакетов нужны права администратора. Открываю UAC...' -ForegroundColor Yellow
        $pwshPath = (Get-Process -Id $PID).Path
        $elevatedArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + $PSCommandPath + '"'))
        try {
            $elevated = Start-Process -FilePath $pwshPath -ArgumentList $elevatedArgs -Verb RunAs -PassThru -Wait
            exit $elevated.ExitCode
        } catch {
            Write-Host 'Запуск с правами администратора отменён. Удаление не выполнено.' -ForegroundColor Red
            exit 1
        }
    }
}

# ----- Stop processes --------------------------------------------------------
Write-Step 'Остановка Komorebi, whkd, Zebar и Flow Launcher'
if (Test-Path -LiteralPath $Komorebic -PathType Leaf) {
    try { & $Komorebic stop 2>$null | Out-Null } catch { }
    Start-Sleep -Milliseconds 800
}
Get-Process -Name 'komorebi-bar', 'komorebi', 'whkd', 'zebar', 'Executor', 'Flow.Launcher', 'Komorebi-NoTitlebarMaximize', 'Komorebi-WorkAreaGuard', 'Komorebi-WinKeyGuard', 'Komorebi-Omarchy-Launcher' -ErrorAction SilentlyContinue |
    Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 1500
Write-Host '  процессы остановлены'

# ----- Restore pre-existing configuration -----------------------------------
Write-Step 'Восстановление прежних конфигураций и очистка файлов'
Restore-Or-Remove (Join-Path $BackupRoot 'komorebi.json') (Join-Path $HomeDir 'komorebi.json') 'komorebi.json'
Restore-Or-Remove (Join-Path $BackupRoot 'whkdrc') $WhkdConfig 'whkdrc'

# Flow Launcher keeps user data across uninstall; restore only what our installer changed.
$flowSettingsBackup = Join-Path $BackupRoot 'Flow-Settings.json'
if (Test-Path -LiteralPath $flowSettingsBackup -PathType Leaf) {
    try {
        New-Item -ItemType Directory -Force -Path $FlowSettingsDir | Out-Null
        Copy-Item -LiteralPath $flowSettingsBackup -Destination $FlowSettings -Force -ErrorAction Stop
        Write-Host '  восстановлены прежние настройки Flow Launcher'
    } catch {
        $Failures.Add("Не удалось восстановить настройки Flow Launcher: $($_.Exception.Message)")
    }
}
$flowThemeBackup = Join-Path $BackupRoot 'Flow-Themes\Komorebi Omarchy.xaml'
if (Test-Path -LiteralPath $flowThemeBackup -PathType Leaf) {
    New-Item -ItemType Directory -Force -Path $FlowThemesDir | Out-Null
    Copy-Item -LiteralPath $flowThemeBackup -Destination $FlowThemeDest -Force
    Write-Host '  восстановлена прежняя тема Flow Launcher с тем же именем'
} elseif (Test-Path -LiteralPath $FlowThemeDest -PathType Leaf) {
    Remove-PathSafe $FlowThemeDest
}

if (Test-Path -LiteralPath $ZebarBackupFile -PathType Leaf) {
    try {
        Copy-Item -LiteralPath $ZebarBackupFile -Destination $ZebarSettings -Force -ErrorAction Stop
        Write-Host '  восстановлен прежний settings.json Zebar'
    } catch {
        $Failures.Add("Не удалось восстановить settings.json Zebar: $($_.Exception.Message)")
    }
} elseif (Test-Path -LiteralPath $ZebarAbsentMarker) {
    Remove-PathSafe $ZebarSettings
} elseif (Test-Path -LiteralPath $ZebarSettings -PathType Leaf) {
    # Backup unavailable (for example the installer was copied onto an already configured machine).
    # At least remove our widget from Zebar's startup list without touching the old Omarchy pack.
    try {
        $settings = Get-Content -Raw -LiteralPath $ZebarSettings | ConvertFrom-Json
        if ($settings.PSObject.Properties.Name -contains 'startupConfigs') {
            $settings.startupConfigs = @($settings.startupConfigs | Where-Object { $_.pack -ne 'komorebi-omarchy' })
            $settings | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $ZebarSettings -Encoding utf8
            Write-Host '  наша панель удалена из startupConfigs Zebar'
        }
    } catch {
        $Failures.Add("Не удалось обновить settings.json Zebar: $($_.Exception.Message)")
    }
}

# ----- Autostart shortcuts ---------------------------------------------------
Remove-OwnedShortcut (Join-Path $Startup 'komorebi.lnk') 'komorebic*.exe' 'Komorebi + whkd'
Remove-OwnedShortcut (Join-Path $Startup 'Zebar topbar.lnk') 'zebar.exe' 'Zebar topbar'
Remove-OwnedShortcut (Join-Path $Startup 'Flow Launcher.lnk') 'Flow.Launcher.exe' 'Flow Launcher'
Remove-OwnedShortcut (Join-Path $Startup 'Komorebi Omarchy.lnk') @('powershell*.exe', 'Komorebi-Omarchy-Launcher.exe') 'Komorebi Omarchy logon launcher'
$autostartTask = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
if ($autostartTask) {
    try {
        Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction Stop
        Write-Host "  удалена задача автозапуска: $TaskName"
    } catch {
        $Failures.Add("Не удалось удалить задачу автозапуска $TaskName : $($_.Exception.Message)")
    }
}

# ----- Owned files and runtime data -----------------------------------------
Remove-PathSafe $ConfigDir
Remove-PathSafe $PackDest
Remove-PathSafe (Join-Path $env:LOCALAPPDATA 'komorebi')

# A process launched from the old startup shortcut can race with the first stop.
# The shortcut is gone now, so stop any survivor again before MSI uninstall.
Get-Process -Name 'komorebi-bar', 'komorebi', 'whkd', 'zebar', 'Executor', 'Flow.Launcher', 'Komorebi-NoTitlebarMaximize', 'Komorebi-WorkAreaGuard', 'Komorebi-WinKeyGuard', 'Komorebi-Omarchy-Launcher' -ErrorAction SilentlyContinue |
    Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 1000

# ----- WinGet packages -------------------------------------------------------
if (-not $KeepPackages) {
    Write-Step 'Удаление пакетов WinGet'
    Update-ProcessPath
    $winget = (Get-Command winget.exe -ErrorAction SilentlyContinue).Source
    if (-not $winget) { $winget = Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps\winget.exe' }
    $packages = @(
        @{ Id = 'MartinBresson.Executor'; Name = 'Executor' },
        @{ Id = 'Flow-Launcher.Flow-Launcher'; Name = 'Flow Launcher' },
        @{ Id = 'glzr-io.zebar'; Name = 'Zebar' },
        @{ Id = 'LGUG2Z.whkd'; Name = 'whkd' },
        @{ Id = 'LGUG2Z.komorebi'; Name = 'Komorebi' }
    )
    foreach ($package in $packages) {
        if (-not (Test-Path -LiteralPath $winget -PathType Leaf)) {
            $Failures.Add("winget не найден; пакет $($package.Id) не удалён.")
            continue
        }
        if (-not (Test-WingetInstalled $package.Id)) {
            Write-Host "  уже отсутствует: $($package.Name)"
            continue
        }
        Write-Host "  удаляется: $($package.Name) ($($package.Id))..."
        & $winget uninstall --id $package.Id --exact --silent --accept-source-agreements --disable-interactivity
        if ($LASTEXITCODE -ne 0) { $Failures.Add("WinGet не смог удалить $($package.Id) (код $LASTEXITCODE).") }
    }
} else {
    Write-Step 'Пакеты WinGet оставлены (-KeepPackages)'
}

Write-Host ''
if ($Failures.Count) {
    Write-Host 'Удаление завершено с замечаниями:' -ForegroundColor Yellow
    $Failures | ForEach-Object { Write-Host "  - $_" -ForegroundColor Yellow }
    exit 1
}

if ($KeepPackages) {
    Write-Host 'Готово. Конфигурация, верхняя панель и автозапуск удалены; пакеты WinGet оставлены (-KeepPackages).' -ForegroundColor Green
} else {
    Write-Host 'Готово. Komorebi, whkd, Zebar topbar, Flow Launcher и конфигурация этого setup удалены.' -ForegroundColor Green
}
Write-Host 'Прежние настройки Flow Launcher восстановлены; старый пакет Zebar omarchy, прочие конфигурации и посторонние ярлыки не изменялись.' -ForegroundColor Green
Write-Host 'При необходимости перезагрузите Windows, чтобы очистить оставшиеся фоновые процессы оболочки.' -ForegroundColor DarkGray
