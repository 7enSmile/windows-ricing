#Requires -Version 7.0
<#
    Full, idempotent install of the Komorebi + Omarchy-style desktop setup.
    Run from PowerShell 7:
        pwsh -NoProfile -ExecutionPolicy Bypass -File .\Install-All.ps1
    Use -NoStart to install/update files without launching the desktop components.
#>
[CmdletBinding()]
param(
    [switch]$NoStart
)

$ErrorActionPreference = 'Stop'
$Root = $PSScriptRoot
$Stage = Join-Path $Root 'stage'
$PackSource = Join-Path $Root 'zebar-pack'
$HomeDir = $env:USERPROFILE.TrimEnd('\')
$ConfigDir = Join-Path $HomeDir '.config\komorebi-omarchy'
$WhkdConfig = Join-Path $HomeDir '.config\whkdrc'
$ZebarDir = Join-Path $HomeDir '.glzr\zebar'
$PackDest = Join-Path $ZebarDir 'komorebi-omarchy'
$Startup = [Environment]::GetFolderPath('Startup')
$TaskName = 'Komorebi Omarchy'
$LauncherScriptSource = Join-Path $Stage 'Start-Omarchy.ps1'
$LauncherScript = Join-Path $ConfigDir 'Start-Omarchy.ps1'
$LauncherHostSource = Join-Path $Stage 'OmarchyLauncher.cs'
$LauncherHostSourceInstalled = Join-Path $ConfigDir 'OmarchyLauncher.cs'
$LauncherHostExe = Join-Path $ConfigDir 'Komorebi-Omarchy-Launcher.exe'
$LauncherHostProcessName = 'Komorebi-Omarchy-Launcher'
$NoMaxSource = Join-Path $Stage 'NoTitlebarMaximize.cs'
$NoMaxSourceInstalled = Join-Path $ConfigDir 'NoTitlebarMaximize.cs'
$NoMaxExe = Join-Path $ConfigDir 'Komorebi-NoTitlebarMaximize.exe'
$NoMaxProcessName = 'Komorebi-NoTitlebarMaximize'
# WorkAreaGuard was removed: the Windows taskbar is always hidden and the
# work-area offsets are static. These names only clean up legacy installs.
$LegacyWorkAreaSourceInstalled = Join-Path $ConfigDir 'WorkAreaGuard.cs'
$LegacyWorkAreaExe = Join-Path $ConfigDir 'Komorebi-WorkAreaGuard.exe'
$LegacyWorkAreaProcessName = 'Komorebi-WorkAreaGuard'
$LegacyWorkAreaLog = Join-Path $env:TEMP 'komorebi-workarea-guard.log'
$WinKeySource = Join-Path $Stage 'WinKeyGuard.cs'
$WinKeySourceInstalled = Join-Path $ConfigDir 'WinKeyGuard.cs'
$WinKeyExe = Join-Path $ConfigDir 'Komorebi-WinKeyGuard.exe'
$WinKeyProcessName = 'Komorebi-WinKeyGuard'
$CscExe = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
$BackupRoot = Join-Path $ConfigDir 'backup-before-install'
$ZebarBackupDir = Join-Path $ConfigDir 'backup-zebar'
$ZebarBackupFile = Join-Path $ZebarBackupDir 'settings-before-komorebi-topbar.json'
$ZebarAbsentMarker = Join-Path $ZebarBackupDir 'settings-absent.flag'
$ExecutorExe = Join-Path $env:ProgramFiles 'Executor\Executor.exe'
$ExecutorDataDir = Join-Path $env:APPDATA 'Executor'
$ExecutorIni = Join-Path $ExecutorDataDir 'executor.ini'
$ExecutorSkinDir = Join-Path $ExecutorDataDir 'skins'
$ExecutorSkinSource = Join-Path $Root 'executor\komorebi_omarchy.skn'
$ExecutorSkinDest = Join-Path $ExecutorSkinDir 'komorebi_omarchy.skn'
$ExecutorDefaultIniSource = Join-Path $Root 'executor\executor-default.ini'
$ZebarExe = Join-Path $env:ProgramFiles 'glzr.io\Zebar\zebar.exe'
$Komorebic = Join-Path $env:ProgramFiles 'komorebi\bin\komorebic.exe'
$KomorebiStart = Join-Path $env:ProgramFiles 'komorebi\bin\komorebic-no-console.exe'
$WhkdExe = Join-Path $env:ProgramFiles 'whkd\bin\whkd.exe'
$NerdFontRegularSource = Join-Path $PackSource 'JetBrainsMonoNerdFont-Regular.ttf'
$NerdFontBoldSource = Join-Path $PackSource 'JetBrainsMonoNerdFont-Bold.ttf'
$Utf8NoBom = [System.Text.UTF8Encoding]::new($false)

function Write-Step([string]$Message) {
    Write-Host "`n== $Message ==" -ForegroundColor Cyan
}

function Update-ProcessPath {
    $machine = [Environment]::GetEnvironmentVariable('Path', 'Machine')
    $user = [Environment]::GetEnvironmentVariable('Path', 'User')
    $env:Path = ($machine, $user -join ';')
}

function Convert-TemplateText([string]$Text) {
    $escaped = $HomeDir.Replace('\', '\\')
    $slashed = $HomeDir.Replace('\', '/')
    return $Text.
        Replace('{{USER_HOME_ESCAPED}}', $escaped).
        Replace('{{USER_HOME_SLASHED}}', $slashed).
        Replace('{{USER_HOME}}', $HomeDir)
}

function Read-Template([string]$Path) {
    return Convert-TemplateText ([IO.File]::ReadAllText($Path))
}

function Backup-IfNeeded([string]$Destination, [string]$Key) {
    if (-not (Test-Path -LiteralPath $Destination -PathType Leaf)) { return }
    $backup = Join-Path $BackupRoot $Key
    if (Test-Path -LiteralPath $backup) { return }
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $backup) | Out-Null
    Copy-Item -LiteralPath $Destination -Destination $backup -Force
}

function Install-TemplateFile([string]$Source, [string]$Destination, [string]$BackupKey = '') {
    $bytes = $Utf8NoBom.GetBytes((Read-Template $Source))
    if (Test-Path -LiteralPath $Destination -PathType Leaf) {
        $existing = [IO.File]::ReadAllBytes($Destination)
        if ([Linq.Enumerable]::SequenceEqual([byte[]]$existing, [byte[]]$bytes)) {
            Write-Host "  без изменений: $Destination"
            return
        }
        if ($BackupKey) { Backup-IfNeeded $Destination $BackupKey }
    }
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $Destination) | Out-Null
    [IO.File]::WriteAllBytes($Destination, $bytes)
    Write-Host "  установлен:   $Destination"
}

function Install-BinaryCopy([string]$Source, [string]$Destination) {
    if (Test-Path -LiteralPath $Destination -PathType Leaf) {
        if ((Get-FileHash -LiteralPath $Source).Hash -eq (Get-FileHash -LiteralPath $Destination).Hash) {
            Write-Host "  без изменений: $Destination"
            return
        }
    }
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $Destination) | Out-Null
    Copy-Item -LiteralPath $Source -Destination $Destination -Force
    Write-Host "  установлен:   $Destination"
}

function Install-UserFont([string]$Source, [string]$FileName, [string]$RegistryName) {
    # Install for the current user only (no administrator rights required).
    # The font is bundled with the package so setup does not need the internet.
    $fontDir = Join-Path $env:LOCALAPPDATA 'Microsoft\Windows\Fonts'
    $destination = Join-Path $fontDir $FileName
    New-Item -ItemType Directory -Force -Path $fontDir | Out-Null
    $needsCopy = $true
    if (Test-Path -LiteralPath $destination -PathType Leaf) {
        $needsCopy = (Get-FileHash -LiteralPath $Source).Hash -ne (Get-FileHash -LiteralPath $destination).Hash
    }
    if ($needsCopy) {
        Copy-Item -LiteralPath $Source -Destination $destination -Force
    }

    $fontRegistry = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Fonts'
    if (-not (Test-Path -LiteralPath $fontRegistry)) {
        New-Item -Path $fontRegistry -Force | Out-Null
    }
    $registered = (Get-ItemProperty -LiteralPath $fontRegistry -Name $RegistryName -ErrorAction SilentlyContinue).$RegistryName
    if ($registered -ne $destination) {
        New-ItemProperty -LiteralPath $fontRegistry -Name $RegistryName -Value $destination -PropertyType String -Force | Out-Null
    }

    if (-not ('OmarchyFontInstaller' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class OmarchyFontInstaller {
    [DllImport("gdi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern int AddFontResourceW(string fileName);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern IntPtr SendMessageTimeoutW(IntPtr hWnd, uint msg, UIntPtr wParam, IntPtr lParam, uint flags, uint timeout, out UIntPtr result);
    public static void Notify() {
        UIntPtr result;
        SendMessageTimeoutW(new IntPtr(0xffff), 0x001d, UIntPtr.Zero, IntPtr.Zero, 2, 1000, out result);
    }
}
'@
    }
    [void][OmarchyFontInstaller]::AddFontResourceW($destination)
    [OmarchyFontInstaller]::Notify()
    Write-Host "  шрифт установлен для пользователя: $RegistryName -> $destination"
}

function Install-WingetPackage([string]$Id, [string]$Version, [string]$ProbePath) {
    if (Test-Path -LiteralPath $ProbePath -PathType Leaf) {
        Write-Host "  уже установлен: $Id $Version"
        return
    }
    $winget = (Get-Command winget.exe -ErrorAction SilentlyContinue).Source
    if (-not $winget) {
        $winget = Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps\winget.exe'
    }
    if (-not (Test-Path -LiteralPath $winget)) {
        throw "Не найден winget. Установите App Installer из Microsoft Store и повторите."
    }
    Write-Host "  устанавливается: $Id $Version (WinGet)..."
    & $winget install --id $Id --version $Version --exact --source winget --silent `
        --accept-package-agreements --accept-source-agreements --disable-interactivity
    if ($LASTEXITCODE -ne 0) { throw "WinGet не смог установить $Id $Version (код $LASTEXITCODE)." }
    if (-not (Test-Path -LiteralPath $ProbePath -PathType Leaf)) {
        throw "После установки $Id не найден ожидаемый файл: $ProbePath"
    }
}

function Stop-DesktopProcesses {
    if (Test-Path -LiteralPath $Komorebic -PathType Leaf) {
        & $Komorebic stop 2>$null | Out-Null
        Start-Sleep -Milliseconds 700
    }
    Get-Process -Name 'komorebi-bar', 'komorebi', 'whkd', 'zebar', 'Executor', 'Flow.Launcher', $NoMaxProcessName, $LegacyWorkAreaProcessName, $WinKeyProcessName, $LauncherHostProcessName -ErrorAction SilentlyContinue |
        Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 1200
}

function New-ShortcutFile {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$TargetPath,
        [string]$Arguments = '',
        [string]$WorkingDirectory = '',
        [int]$WindowStyle = 1,
        [string]$Description = ''
    )
    $shell = New-Object -ComObject WScript.Shell
    $shortcut = $shell.CreateShortcut($Path)
    $shortcut.TargetPath = $TargetPath
    $shortcut.Arguments = $Arguments
    $shortcut.WorkingDirectory = $WorkingDirectory
    $shortcut.WindowStyle = $WindowStyle
    $shortcut.Description = $Description
    $shortcut.Save()
    Write-Host "  ярлык: $Path"
}

# ----- Validate payload ------------------------------------------------------
Write-Step 'Проверка исходных файлов'
$required = @(
    (Join-Path $Stage 'komorebi.json'),
    (Join-Path $Stage 'whkdrc'),
    (Join-Path $Stage 'Toggle-Scratchpad.ps1'),
    (Join-Path $Stage 'Switch-InputLanguage.ps1'),
    (Join-Path $Stage 'Restart-KomorebiHotkeys.ps1'),
    (Join-Path $Stage 'Open-Executor.ps1'),
    (Join-Path $Stage 'Bar-Backend.ps1'),
    $LauncherScriptSource,
    $LauncherHostSource,
    $NoMaxSource,
    $WinKeySource,
    $ExecutorSkinSource,
    $ExecutorDefaultIniSource,
    (Join-Path $PackSource 'bar.html'),
    (Join-Path $PackSource 'bar.css'),
    (Join-Path $PackSource 'bar-fonts.css'),
    (Join-Path $PackSource 'bar.js'),
    (Join-Path $PackSource 'panel.css'),
    (Join-Path $PackSource 'wifi-panel.html'),
    (Join-Path $PackSource 'wifi-panel.js'),
    (Join-Path $PackSource 'bluetooth-panel.html'),
    (Join-Path $PackSource 'bluetooth-panel.js'),
    (Join-Path $PackSource 'audio-panel.html'),
    (Join-Path $PackSource 'audio-panel.js'),
    (Join-Path $PackSource 'power-panel.html'),
    (Join-Path $PackSource 'power-panel.js'),
    (Join-Path $PackSource 'zpack.json'),
    (Join-Path $PackSource 'zebar.mjs'),
    $NerdFontRegularSource,
    $NerdFontBoldSource
)
$missing = @($required | Where-Object { -not (Test-Path -LiteralPath $_ -PathType Leaf) })
if ($missing.Count) { throw "В папке установщика не хватает файлов:`n$($missing -join "`n")" }
Write-Host "  исходники на месте: $Root"

# ----- Packages --------------------------------------------------------------
Write-Step 'Установка пакетов WinGet'
Install-WingetPackage 'LGUG2Z.komorebi' '0.1.41' $Komorebic
Install-WingetPackage 'LGUG2Z.whkd' '0.2.10' $WhkdExe
Install-WingetPackage 'glzr-io.zebar' '3.3.1' $ZebarExe
Install-WingetPackage 'MartinBresson.Executor' '2.5.3' $ExecutorExe
Update-ProcessPath

# ----- Fonts -----------------------------------------------------------------
Write-Step 'Установка шрифта JetBrainsMono NF (Nerd Font) для панели и Executor'
Install-UserFont $NerdFontRegularSource 'JetBrainsMonoNerdFont-Regular.ttf' 'JetBrainsMono NF Regular (TrueType)'
Install-UserFont $NerdFontBoldSource 'JetBrainsMonoNerdFont-Bold.ttf' 'JetBrainsMono NF Bold (TrueType)'

# ----- Stop old instances, back up original settings -------------------------
Write-Step 'Остановка текущих процессов и резервные копии'
Stop-DesktopProcesses
New-Item -ItemType Directory -Force -Path $ConfigDir, $ZebarDir | Out-Null

$zebarSettingsPath = Join-Path $ZebarDir 'settings.json'
$zebarSettingsHadOurPack = $false
if (Test-Path -LiteralPath $zebarSettingsPath -PathType Leaf) {
    try {
        $oldSettings = Get-Content -Raw -LiteralPath $zebarSettingsPath | ConvertFrom-Json
        $zebarSettingsHadOurPack = @($oldSettings.startupConfigs | Where-Object { $_.pack -eq 'komorebi-omarchy' }).Count -gt 0
    } catch { $zebarSettingsHadOurPack = $false }
}
if (-not (Test-Path -LiteralPath $ZebarBackupFile) -and -not (Test-Path -LiteralPath $ZebarAbsentMarker)) {
    New-Item -ItemType Directory -Force -Path $ZebarBackupDir | Out-Null
    if (Test-Path -LiteralPath $zebarSettingsPath -PathType Leaf) {
        if (-not $zebarSettingsHadOurPack) {
            Copy-Item -LiteralPath $zebarSettingsPath -Destination $ZebarBackupFile -Force
            Write-Host "  сохранён исходный settings.json Zebar"
        }
    } else {
        New-Item -ItemType File -Force -Path $ZebarAbsentMarker | Out-Null
    }
}
Write-Host '  резервные копии проверены'

# ----- Configs and launcher scripts ------------------------------------------
Write-Step 'Установка конфигурации Komorebi, whkd и вспомогательных скриптов'
Install-TemplateFile (Join-Path $Stage 'komorebi.json') (Join-Path $HomeDir 'komorebi.json') 'komorebi.json'
Install-TemplateFile (Join-Path $Stage 'whkdrc') $WhkdConfig 'whkdrc'
foreach ($name in 'Toggle-Scratchpad.ps1', 'Switch-InputLanguage.ps1', 'Restart-KomorebiHotkeys.ps1', 'Open-Executor.ps1', 'Bar-Backend.ps1', 'Start-Omarchy.ps1', 'OmarchyLauncher.cs', 'NoTitlebarMaximize.cs', 'WinKeyGuard.cs') {
    Install-TemplateFile (Join-Path $Stage $name) (Join-Path $ConfigDir $name)
}
# Static offsets make the old polling guard unnecessary; remove its files if
# they were installed by a previous version of this package.
foreach ($legacyFile in @($LegacyWorkAreaExe, $LegacyWorkAreaSourceInstalled, $LegacyWorkAreaLog)) {
    if (Test-Path -LiteralPath $legacyFile -PathType Leaf) {
        Remove-Item -LiteralPath $legacyFile -Force
        Write-Host "  удалён устаревший компонент: $legacyFile"
    }
}
# Documentation contains literal placeholder examples; install it verbatim.
Install-BinaryCopy (Join-Path $Root 'README.md') (Join-Path $ConfigDir 'README.md')

# ----- Titlebar double-click guard -----------------------------------------
Write-Step 'Сборка защитника от разворачивания окна двойным щелчком'
if (-not (Test-Path -LiteralPath $CscExe -PathType Leaf)) { throw "Не найден компилятор .NET Framework: $CscExe" }
if (Test-Path -LiteralPath $NoMaxExe -PathType Leaf) { Remove-Item -LiteralPath $NoMaxExe -Force }
$compileOutput = & $CscExe '/nologo' '/target:winexe' '/optimize+' ('/out:' + $NoMaxExe) $NoMaxSourceInstalled 2>&1 | Out-String
if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $NoMaxExe -PathType Leaf)) {
    throw "Не удалось скомпилировать защитник двойного щелчка:`n$compileOutput"
}
Write-Host "  собран: $NoMaxExe"

Write-Step 'Сборка защитника от открытия Пуска одиночным нажатием Win'
if (Test-Path -LiteralPath $WinKeyExe -PathType Leaf) { Remove-Item -LiteralPath $WinKeyExe -Force }
$compileOutput = & $CscExe '/nologo' '/target:winexe' '/optimize+' ('/out:' + $WinKeyExe) $WinKeySourceInstalled 2>&1 | Out-String
if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $WinKeyExe -PathType Leaf)) {
    throw "Не удалось скомпилировать защитник клавиши Windows:`n$compileOutput"
}
Write-Host "  собран: $WinKeyExe"

Write-Step 'Сборка невидимого хоста автозапуска без консоли'
if (Test-Path -LiteralPath $LauncherHostExe -PathType Leaf) { Remove-Item -LiteralPath $LauncherHostExe -Force }
$compileOutput = & $CscExe '/nologo' '/target:winexe' '/optimize+' ('/out:' + $LauncherHostExe) $LauncherHostSourceInstalled 2>&1 | Out-String
if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $LauncherHostExe -PathType Leaf)) {
    throw "Не удалось собрать хост автозапуска:`n$compileOutput"
}
Write-Host "  собран: $LauncherHostExe"

# ----- Executor theme, hotkey and settings -----------------------------------
Write-Step 'Настройка Executor: горячая клавиша и тема Komorebi Omarchy'
New-Item -ItemType Directory -Force -Path $ExecutorDataDir, $ExecutorSkinDir | Out-Null
if (-not (Test-Path -LiteralPath $ExecutorIni -PathType Leaf)) {
    Copy-Item -LiteralPath $ExecutorDefaultIniSource -Destination $ExecutorIni -Force
    Write-Host '  создан первоначальный executor.ini из шаблона комплекта'
} else {
    $executorBackup = Join-Path $BackupRoot 'Executor-executor.ini'
    if (-not (Test-Path -LiteralPath $executorBackup)) {
        New-Item -ItemType Directory -Force -Path $BackupRoot | Out-Null
        Copy-Item -LiteralPath $ExecutorIni -Destination $executorBackup -Force
        Write-Host '  сохранена резервная копия прежнего executor.ini'
    }
}
Copy-Item -LiteralPath $ExecutorSkinSource -Destination $ExecutorSkinDest -Force

function Convert-RgbToColorRef([string]$Hex) {
    $clean = $Hex.TrimStart('#')
    $r = [Convert]::ToInt32($clean.Substring(0, 2), 16)
    $g = [Convert]::ToInt32($clean.Substring(2, 2), 16)
    $b = [Convert]::ToInt32($clean.Substring(4, 2), 16)
    return [string]($r + ($g -shl 8) + ($b -shl 16))
}

# Alt+Space is registerable (Win+Space is reserved by Windows); whkd keeps
# Win+Space and calls Open-Executor.ps1, which wakes this warm silent instance.
$executorValues = [ordered]@{
    hotkey = '32'; hotkeyadd = '1'
    skinname = $ExecutorSkinDest
    textcolor = Convert-RgbToColorRef '#F2F2F2'
    textbackcolor = Convert-RgbToColorRef '#090909'
    windowcolor = Convert-RgbToColorRef '#3B3B3B'
    inputwindowcolor = Convert-RgbToColorRef '#3B3B3B'
    outlinecolor = Convert-RgbToColorRef '#3B3B3B'
    titlecolor = Convert-RgbToColorRef '#9B9B9B'
    listtitlecolor = Convert-RgbToColorRef '#9B9B9B'
    fillcolor = Convert-RgbToColorRef '#090909'
    fontname = 'JetBrainsMono NF'; fontsize = '17'; fontbold = '0'; fontcharset = '0'
    listfontname = 'JetBrainsMono NF'; listfontsize = '14'; listrowheight = '38'
    listtitles = '1'; listicons = '1'
    autostart = '0'
    width = '620'
}
$iniLines = [System.Collections.Generic.List[string]]::new([string[]](Get-Content -LiteralPath $ExecutorIni))
$inSetup = $false
$seenKeys = @{}
for ($i = 0; $i -lt $iniLines.Count; $i++) {
    $line = $iniLines[$i]
    if ($line -eq '[Setup]') { $inSetup = $true; continue }
    if ($inSetup -and $line -match '^\[') { break }
    if ($inSetup -and $line -match '^([^=]+)=(.*)$') {
        $key = $Matches[1]
        if ($executorValues.Contains($key)) {
            $iniLines[$i] = "$key=$($executorValues[$key])"
            $seenKeys[$key] = $true
        }
    }
}
foreach ($key in $executorValues.Keys) {
    if (-not $seenKeys.ContainsKey($key)) { $iniLines.Add("$key=$($executorValues[$key])") }
}
[IO.File]::WriteAllLines($ExecutorIni, $iniLines, [System.Text.UTF8Encoding]::new($true))
Write-Host "  тема komorebi_omarchy, JetBrainsMono NF, акцент #090909/#202020/#3B3B3B"
Write-Host "  executor.ini настроен: $ExecutorIni"

# ----- Zebar pack and settings ----------------------------------------------
Write-Step 'Установка Zebar-пакета верхней панели'
New-Item -ItemType Directory -Force -Path $PackDest | Out-Null
foreach ($file in Get-ChildItem -LiteralPath $PackSource -File) {
    if ($file.Extension -in '.js', '.mjs', '.html', '.css', '.json') {
        Install-TemplateFile $file.FullName (Join-Path $PackDest $file.Name)
    } else {
        Install-BinaryCopy $file.FullName (Join-Path $PackDest $file.Name)
    }
}
$zebarSettings = [ordered]@{
    '$schema' = 'https://github.com/glzr-io/zebar/raw/v3.3.1/resources/settings-schema.json'
    startupConfigs = @(
        [ordered]@{ pack = 'komorebi-omarchy'; widget = 'bar'; preset = 'default' }
    )
}
$zebarSettings | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $zebarSettingsPath -Encoding utf8
Write-Host "  settings.json указывает на komorebi-omarchy / bar"

# ----- Autostart via Task Scheduler -----------------------------------------
Write-Step 'Настройка автозапуска через Планировщик задач'
foreach ($name in 'komorebi.lnk', 'Flow Launcher.lnk', 'Zebar topbar.lnk', 'Komorebi Omarchy.lnk') {
    $legacy = Join-Path $Startup $name
    if (Test-Path -LiteralPath $legacy) { Remove-Item -LiteralPath $legacy -Force }
}
$taskRegistered = $false
try {
    $currentUser = [Security.Principal.WindowsIdentity]::GetCurrent().Name
    # Run our GUI-subsystem host, not powershell.exe directly. The host starts
    # Windows PowerShell with CREATE_NO_WINDOW, so Windows Terminal never
    # creates a hidden tab/process that can outlive the logon script.
    $action = New-ScheduledTaskAction -Execute $LauncherHostExe -WorkingDirectory $ConfigDir
    $trigger = New-ScheduledTaskTrigger -AtLogOn -User $currentUser
    $principal = New-ScheduledTaskPrincipal -UserId $currentUser -LogonType Interactive -RunLevel Limited
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
        -StartWhenAvailable -ExecutionTimeLimit ([TimeSpan]::FromMinutes(5)) -MultipleInstances IgnoreNew
    Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Principal $principal `
        -Settings $settings -Description 'Starts Komorebi, whkd, Zebar topbar and warm Executor at logon without a console window' -Force | Out-Null
    $taskRegistered = $true
    Write-Host "  задача Планировщика: $TaskName (триггер — вход текущего пользователя, хост без консоли)"
} catch {
    Write-Warning "Не удалось зарегистрировать задачу Планировщика: $($_.Exception.Message)"
    Write-Warning 'Используется один скрытый ярлык автозапуска как резервный вариант.'
    $fallback = Join-Path $Startup 'Komorebi Omarchy.lnk'
    New-ShortcutFile -Path $fallback -TargetPath $LauncherHostExe `
        -WorkingDirectory $ConfigDir -WindowStyle 7 -Description 'Komorebi Omarchy logon launcher' | Out-Null
}

if ($NoStart) {
    Write-Host "`nУстановка файлов завершена. Запуск пропущен из-за -NoStart." -ForegroundColor Green
    exit 0
}

# ----- Launch ----------------------------------------------------------------
Write-Step 'Запуск Executor, Komorebi и верхней панели'
Update-ProcessPath
Start-Process -FilePath $NoMaxExe -WindowStyle Hidden
Start-Process -FilePath $ExecutorExe -ArgumentList '-s' -WorkingDirectory (Split-Path -Parent $ExecutorExe) -WindowStyle Hidden
Start-Sleep -Seconds 3

$komorebiLauncher = Start-Process -FilePath $Komorebic -ArgumentList 'start', '--whkd' -WindowStyle Hidden -PassThru
if (-not $komorebiLauncher.WaitForExit(20000)) { throw 'komorebic start не завершился за 20 секунд.' }
if ($komorebiLauncher.ExitCode -ne 0) { throw "komorebic start завершился с кодом $($komorebiLauncher.ExitCode)." }
Start-Sleep -Seconds 3

Start-Process -FilePath $ZebarExe -ArgumentList @('startup', '--config-dir', ('"' + $ZebarDir + '"')) `
    -WorkingDirectory $ZebarDir -WindowStyle Hidden
Start-Sleep -Seconds 6

$expected = @('komorebi', 'whkd', 'zebar', 'Executor', $NoMaxProcessName, $WinKeyProcessName)
$missingProcesses = @($expected | Where-Object { -not (Get-Process -Name $_ -ErrorAction SilentlyContinue) })
if ($missingProcesses.Count) {
    throw "После запуска не работают процессы: $($missingProcesses -join ', '). Проверьте журналы и повторите запуск."
}

Write-Host "`nГотово. Komorebi, whkd, Zebar topbar и Executor установлены и запущены." -ForegroundColor Green
Write-Host 'После следующего входа в Windows всё поднимется автоматически; Executor останется прогретым в трее для мгновенного Win + Space.' -ForegroundColor Green
