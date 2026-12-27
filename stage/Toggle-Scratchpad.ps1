$ErrorActionPreference = 'Stop'

$komorebic = 'C:\Program Files\komorebi\bin\komorebic.exe'

try {
    $workspace = (& $komorebic query focused-workspace-name 2>$null | Out-String).Trim().Trim('"')

    if ($workspace -eq 'scratchpad') {
        & $komorebic focus-last-workspace
    }
    else {
        & $komorebic focus-named-workspace scratchpad
    }
}
catch {
    # Never leave a hotkey's persistent shell session terminated by an error.
    Write-Error $_
}
