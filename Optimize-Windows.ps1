# Optional, reversible Windows 11 cleanup for this configuration:
#   1. unload the Windows Search UI and disable web/cloud search suggestions;
#   2. unregister the current user's Widgets Web Experience package.
# Does not modify WSearch (it is already disabled on this machine), Defender,
# Windows Update, audio, network, Bluetooth or StartMenuExperienceHost.
[CmdletBinding()]
param(
    [switch]$UnloadOnly
)

$ErrorActionPreference = 'Stop'
$taskName = 'Komorebi Omarchy - unload SearchHost'
$optimizationDir = Join-Path $env:LOCALAPPDATA 'KomorebiOmarchy\windows-optimization'
$statePath = Join-Path $optimizationDir 'state.json'
$runtimeScript = Join-Path $optimizationDir 'Unload-SearchHost.ps1'
$widgetsPackageName = 'MicrosoftWindows.Client.WebExperience'
$searchWebViewPattern = '--webview-exe-name=SearchHost\.exe'
$widgetsWebViewPattern = '--webview-exe-name=Widgets\.exe'

function Stop-SearchUiProcesses {
    Get-Process -Name 'SearchHost', 'SearchApp' -ErrorAction SilentlyContinue |
        Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 300
    $children = Get-CimInstance Win32_Process -Filter "Name='msedgewebview2.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -match $searchWebViewPattern }
    foreach ($child in @($children)) {
        Stop-Process -Id $child.ProcessId -Force -ErrorAction SilentlyContinue
    }
}

function Stop-WidgetProcesses {
    Get-Process -Name 'Widgets', 'WidgetService' -ErrorAction SilentlyContinue |
        Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 300
    $children = Get-CimInstance Win32_Process -Filter "Name='msedgewebview2.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -match $widgetsWebViewPattern }
    foreach ($child in @($children)) {
        Stop-Process -Id $child.ProcessId -Force -ErrorAction SilentlyContinue
    }
}

if ($UnloadOnly) {
    # Executed by our per-user logon task. Deliberately short-lived: retry just
    # long enough for the shell to stop re-creating SearchHost after a kill.
    $startedAt = Get-Date
    $lastKillAt = $null
    for ($attempt = 0; $attempt -lt 140; $attempt++) {
        $searchProcesses = @(Get-Process -Name 'SearchHost', 'SearchApp' -ErrorAction SilentlyContinue)
        if ($searchProcesses.Count -gt 0) {
            Stop-SearchUiProcesses
            $lastKillAt = Get-Date
        }
        elseif ($null -ne $lastKillAt) {
            if (((Get-Date) - $lastKillAt).TotalSeconds -ge 8) { break }
        }
        elseif (((Get-Date) - $startedAt).TotalSeconds -ge 15) { break }
        Start-Sleep -Milliseconds 500
    }
    exit 0
}

if (-not $IsWindows -and $PSVersionTable.PSVersion.Major -ge 6) {
    throw 'This script is for Windows only.'
}

$registryTargets = @(
    [pscustomobject]@{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\SearchSettings'; Name = 'IsDynamicSearchBoxEnabled'; Value = 0; Kind = 'DWord' },
    [pscustomobject]@{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\SearchSettings'; Name = 'IsDeviceSearchHistoryEnabled'; Value = 0; Kind = 'DWord' },
    [pscustomobject]@{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Search'; Name = 'BingSearchEnabled'; Value = 0; Kind = 'DWord' },
    [pscustomobject]@{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'; Name = 'TaskbarDa'; Value = 0; Kind = 'DWord' }
)

function Get-RegistryValueSnapshot([string]$Path, [string]$Name) {
    $subKey = $Path -replace '^HKCU:\\', ''
    $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($subKey, $false)
    if ($null -eq $key) {
        return [pscustomobject]@{ KeyExisted = $false; ValueExisted = $false; Kind = $null; Value = $null }
    }
    try {
        $valueExists = $false
        foreach ($existingName in $key.GetValueNames()) {
            if ($existingName -ieq $Name) { $valueExists = $true; break }
        }
        if (-not $valueExists) {
            return [pscustomobject]@{ KeyExisted = $true; ValueExisted = $false; Kind = $null; Value = $null }
        }
        $kind = $key.GetValueKind($Name).ToString()
        $value = $key.GetValue($Name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
        return [pscustomobject]@{ KeyExisted = $true; ValueExisted = $true; Kind = $kind; Value = $value }
    }
    finally {
        $key.Dispose()
    }
}

if (Test-Path -LiteralPath $statePath -PathType Leaf) {
    Write-Host "Найдена резервная копия исходного состояния: $statePath"
    Write-Host 'Повторно применяю выбранные настройки, не перезаписывая оригинальный снимок.'
}
else {
    New-Item -ItemType Directory -Force -Path $optimizationDir | Out-Null
    $registryBackup = @()
    foreach ($target in $registryTargets) {
        $snapshot = Get-RegistryValueSnapshot $target.Path $target.Name
        $registryBackup += [pscustomobject]@{
            Path = $target.Path
            Name = $target.Name
            KeyExisted = $snapshot.KeyExisted
            ValueExisted = $snapshot.ValueExisted
            Kind = $snapshot.Kind
            Value = $snapshot.Value
        }
    }

    $task = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
    $taskXml = $null
    if ($task) { $taskXml = Export-ScheduledTask -TaskName $taskName }

    $package = Get-AppxPackage -Name $widgetsPackageName -ErrorAction SilentlyContinue | Select-Object -First 1
    $packageBackup = [pscustomobject]@{
        Name = $widgetsPackageName
        WasInstalled = [bool]$package
        PackageFullName = if ($package) { $package.PackageFullName } else { $null }
        Version = if ($package) { [string]$package.Version } else { $null }
        InstallLocation = if ($package) { $package.InstallLocation } else { $null }
    }

    $state = [ordered]@{
        Version = 1
        CapturedAt = (Get-Date).ToString('o')
        UserSID = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        SearchHostWasRunning = [bool](Get-Process -Name SearchHost -ErrorAction SilentlyContinue)
        Registry = $registryBackup
        Task = [pscustomobject]@{ Name = $taskName; Existed = [bool]$task; Xml = $taskXml }
        Package = $packageBackup
    }
    $state | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $statePath -Encoding utf8
    Write-Host "Сохранено исходное состояние: $statePath"
}

Write-Host 'Применяю настройки поиска и виджетов...'
foreach ($target in $registryTargets) {
    $current = Get-RegistryValueSnapshot $target.Path $target.Name
    if ($current.ValueExisted -and [string]$current.Kind -eq 'DWord' -and [int]$current.Value -eq [int]$target.Value) {
        continue
    }
    if (-not (Test-Path -LiteralPath $target.Path)) {
        New-Item -Path $target.Path -Force | Out-Null
    }
    New-ItemProperty -LiteralPath $target.Path -Name $target.Name -Value $target.Value -PropertyType DWord -Force | Out-Null
}

$currentPackage = Get-AppxPackage -Name $widgetsPackageName -ErrorAction SilentlyContinue
if ($currentPackage) {
    $currentPackage | Remove-AppxPackage -ErrorAction Stop
    Write-Host "Пакет виджетов снят для текущего пользователя: $widgetsPackageName"
}
else {
    Write-Host "Пакет виджетов уже отсутствует: $widgetsPackageName"
}

Stop-WidgetProcesses
Stop-SearchUiProcesses

# Self-contained copy so the logon task does not depend on where the repository
# is moved later. It only runs briefly at logon and exits (no resident daemon).
New-Item -ItemType Directory -Force -Path $optimizationDir | Out-Null
# The logon task uses Windows PowerShell 5.1, which needs a BOM to read this
# UTF-8 file containing Cyrillic messages as Unicode instead of ANSI.
$runtimeSource = [IO.File]::ReadAllText($PSCommandPath, [Text.Encoding]::UTF8)
[IO.File]::WriteAllText($runtimeScript, $runtimeSource, [Text.UTF8Encoding]::new($true))
$currentUser = [Security.Principal.WindowsIdentity]::GetCurrent().Name
$systemPowerShell = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
$taskArgument = '-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File "' + $runtimeScript + '" -UnloadOnly'
$action = New-ScheduledTaskAction -Execute $systemPowerShell -Argument $taskArgument
$trigger = New-ScheduledTaskTrigger -AtLogOn -User $currentUser
$trigger.Delay = 'PT20S'
$principal = New-ScheduledTaskPrincipal -UserId $currentUser -LogonType Interactive -RunLevel Limited
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
    -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 3)
Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Principal $principal `
    -Settings $settings -Description 'One-shot: unloads Windows SearchHost after logon. Remove with Restore-Windows-Optimization.ps1.' -Force | Out-Null

Write-Host 'Подавляю автоматический перезапуск SearchHost...'
& $systemPowerShell -NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File $runtimeScript -UnloadOnly
Start-Sleep -Seconds 2
$searchLeft = @(Get-Process -Name SearchHost -ErrorAction SilentlyContinue)
$widgetsLeft = @(Get-Process -Name Widgets, WidgetService -ErrorAction SilentlyContinue)
Write-Host "SearchHost processes: $($searchLeft.Count); Widgets/WidgetService processes: $($widgetsLeft.Count)"
Write-Host 'Готово. Для полного отката запустите Restore-Windows-Optimization.ps1.'
