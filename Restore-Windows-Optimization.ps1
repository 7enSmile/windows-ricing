# Full rollback of Optimize-Windows.ps1: restores exact original HKCU values,
# removes our logon task and re-registers the original Widgets package.
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$optimizationDir = Join-Path $env:LOCALAPPDATA 'KomorebiOmarchy\windows-optimization'
$statePath = Join-Path $optimizationDir 'state.json'

if (-not (Test-Path -LiteralPath $statePath -PathType Leaf)) {
    throw "Резервная копия не найдена: $statePath. Откатывать нечего."
}
$state = Get-Content -Raw -LiteralPath $statePath | ConvertFrom-Json
if ($state.Version -ne 1) { throw "Неизвестная версия резервной копии: $($state.Version)" }
$currentSid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
if ($state.UserSID -and $state.UserSID -ne $currentSid) {
    throw 'Резервная копия принадлежит другому пользователю Windows.'
}

Write-Host '1/3 Восстановление исходных значений реестра...'
foreach ($entry in @($state.Registry)) {
    $keyExists = Test-Path -LiteralPath $entry.Path
    if ($entry.ValueExisted) {
        $currentValue = $null
        $hasCurrentValue = $false
        if ($keyExists) {
            $currentKey = Get-Item -LiteralPath $entry.Path
            foreach ($propertyName in $currentKey.GetValueNames()) {
                if ($propertyName -ieq $entry.Name) {
                    $hasCurrentValue = $true
                    $currentValue = $currentKey.GetValue($propertyName, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
                    break
                }
            }
        }
        # Do not rewrite a value that already equals its saved original. Some
        # HKCU shell keys are readable by the user but deliberately not writable;
        # skipping unchanged values avoids an unnecessary access-denied rollback.
        if ($hasCurrentValue -and [string]$currentValue -ceq [string]$entry.Value) { continue }
        if (-not $keyExists) { New-Item -Path $entry.Path -Force | Out-Null }
        $kind = if ($entry.Kind) { $entry.Kind } else { 'DWord' }
        New-ItemProperty -LiteralPath $entry.Path -Name $entry.Name -Value $entry.Value -PropertyType $kind -Force | Out-Null
    }
    elseif ($keyExists) {
        $item = Get-Item -LiteralPath $entry.Path
        $hasValue = $false
        foreach ($propertyName in $item.GetValueNames()) {
            if ($propertyName -ieq $entry.Name) { $hasValue = $true; break }
        }
        if ($hasValue) { Remove-ItemProperty -LiteralPath $entry.Path -Name $entry.Name -Force }
    }
}
# Remove only policy keys that did not exist before optimization and are now
# empty. Never delete a non-empty key that something else uses.
foreach ($group in @($state.Registry | Where-Object { -not $_.KeyExisted } | Group-Object Path)) {
    $keyPath = $group.Name
    if (-not (Test-Path -LiteralPath $keyPath)) { continue }
    $item = Get-Item -LiteralPath $keyPath
    if ($item.SubKeyCount -eq 0 -and $item.ValueCount -eq 0) {
        Remove-Item -LiteralPath $keyPath -Force
    }
}

Write-Host '2/3 Восстановление задачи входа...'
$task = Get-ScheduledTask -TaskName $state.Task.Name -ErrorAction SilentlyContinue
if ($state.Task.Existed) {
    if ($task) { Unregister-ScheduledTask -TaskName $state.Task.Name -Confirm:$false }
    if ($state.Task.Xml) {
        Register-ScheduledTask -Xml $state.Task.Xml -TaskName $state.Task.Name -Force | Out-Null
    }
}
elseif ($task) {
    Unregister-ScheduledTask -TaskName $state.Task.Name -Confirm:$false
}

$runtimeScript = Join-Path $optimizationDir 'Unload-SearchHost.ps1'
if (Test-Path -LiteralPath $runtimeScript) { Remove-Item -LiteralPath $runtimeScript -Force }

Write-Host '3/3 Восстановление пакета виджетов...'
if ($state.Package.WasInstalled -eq $true) {
    $installed = Get-AppxPackage -Name $state.Package.Name -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $installed) {
        $manifest = Join-Path $state.Package.InstallLocation 'AppxManifest.xml'
        if (-not (Test-Path -LiteralPath $manifest -PathType Leaf)) {
            throw "Исходный пакет не найден по сохранённому пути: $manifest. Установите Windows Web Experience Pack из Microsoft Store, затем повторите откат."
        }
        Add-AppxPackage -DisableDevelopmentMode -Register $manifest -ErrorAction Stop
        $installed = Get-AppxPackage -Name $state.Package.Name -ErrorAction SilentlyContinue | Select-Object -First 1
    }
    if (-not $installed) { throw 'Не удалось снова зарегистрировать исходный пакет виджетов.' }
    Write-Host "Пакет восстановлен: $($installed.PackageFullName)"
}

$searchRunning = @(Get-Process -Name SearchHost -ErrorAction SilentlyContinue).Count
Write-Host "Готово. Значения реестра и задача входа возвращены; SearchHost сейчас в памяти: $searchRunning (Windows запустит его при следующем открытии поиска)."
Remove-Item -LiteralPath $optimizationDir -Recurse -Force
