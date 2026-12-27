# Reload whkdrc without restarting Komorebi (and without closing any windows).
$ErrorActionPreference = 'Stop'

$whkd = 'C:\Program Files\whkd\bin\whkd.exe'
$env:Path = 'C:\Program Files\komorebi\bin;C:\Program Files\whkd\bin;' + $env:Path

try {
    Get-Process -Name 'whkd' -ErrorAction SilentlyContinue | Stop-Process -Force
    Start-Sleep -Milliseconds 300
    Start-Process -FilePath $whkd -WindowStyle Hidden
}
catch {
    Write-Error $_
}
