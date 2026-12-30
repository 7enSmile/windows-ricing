# Backend for the Omarchy-style Zebar top bar.
# Windows PowerShell 5.1 compatible: WinRT Bluetooth projection requires it.
param(
    [ValidateSet(
        'snapshot', 'workspace-snapshot', 'battery-status', 'bluetooth', 'bluetooth-devices', 'bluetooth-toggle',
        'wifi-state', 'wifi-toggle', 'wifi-connect', 'focus', 'focus-workspace', 'launch-pinned',
        'audio-default', 'power-lock', 'power-sleep', 'power-signout',
        'power-restart', 'power-shutdown', 'switch-language'
    )]
    [string]$Action = 'snapshot',
    [long]$Hwnd = 0,
    [string]$Shortcut = '',
    [string]$Ssid = '',
    [string]$Password = '',
    [string]$DeviceId = '',
    [int]$WorkspaceIndex = -1
)

$ErrorActionPreference = 'Stop'
$utf8 = New-Object System.Text.UTF8Encoding($false)
[Console]::OutputEncoding = $utf8
$OutputEncoding = $utf8

$komorebic = 'C:\Program Files\komorebi\bin\komorebic.exe'
$pinDir = Join-Path $env:APPDATA 'Microsoft\Internet Explorer\Quick Launch\User Pinned\TaskBar'
$configDir = Join-Path $env:USERPROFILE '.config\komorebi-omarchy'

Add-Type -AssemblyName System.Drawing
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;
public static class KomoBarNative {
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern void SwitchToThisWindow(IntPtr hWnd, bool altTab);
    [DllImport("user32.dll")] public static extern bool BringWindowToTop(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool LockWorkStation();
    [DllImport("powrprof.dll")] public static extern bool SetSuspendState(bool hibernate, bool forceCritical, bool disableWakeEvent);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern IntPtr FindWindowEx(IntPtr parent, IntPtr after, string className, string windowTitle);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint processId);
    // UWP apps are hosted by ApplicationFrameHost.exe. Their real app process
    // owns the visible CoreWindow child; its executable carries the app icon.
    public static uint HostedCoreProcessId(IntPtr frame) {
        IntPtr child = IntPtr.Zero;
        while ((child = FindWindowEx(frame, child, "Windows.UI.Core.CoreWindow", null)) != IntPtr.Zero) {
            uint pid;
            GetWindowThreadProcessId(child, out pid);
            if (pid != 0) return pid;
        }
        return 0;
    }
}
'@

function Get-IconDataUrl {
    param([string]$Path)
    try {
        if (-not $Path) { return $null }
        $expanded = [Environment]::ExpandEnvironmentVariables($Path.Trim().Trim('"'))
        if ($expanded -match '^(.*?),\s*-?\d+$') { $expanded = $Matches[1].Trim('"') }
        if (-not (Test-Path -LiteralPath $expanded -PathType Leaf)) { return $null }
        $icon = [System.Drawing.Icon]::ExtractAssociatedIcon($expanded)
        if (-not $icon) { return $null }
        $bmp = $icon.ToBitmap()
        $stream = New-Object IO.MemoryStream
        $bmp.Save($stream, [System.Drawing.Imaging.ImageFormat]::Png)
        $base64 = [Convert]::ToBase64String($stream.ToArray())
        $stream.Dispose(); $bmp.Dispose(); $icon.Dispose()
        return 'data:image/png;base64,' + $base64
    } catch { return $null }
}

function Get-PinnedApps {
    $items = New-Object System.Collections.ArrayList
    if (-not (Test-Path -LiteralPath $pinDir)) { return @() }
    $shell = New-Object -ComObject WScript.Shell
    foreach ($file in @(Get-ChildItem -LiteralPath $pinDir -Filter '*.lnk' -ErrorAction SilentlyContinue | Sort-Object Name)) {
        try {
            $lnk = $shell.CreateShortcut($file.FullName)
            $iconSource = $lnk.IconLocation
            if (-not $iconSource) { $iconSource = $lnk.TargetPath }
            $icon = Get-IconDataUrl $iconSource
            if (-not $icon -and $lnk.TargetPath) { $icon = Get-IconDataUrl $lnk.TargetPath }
            $exe = if ($lnk.TargetPath) { [IO.Path]::GetFileName($lnk.TargetPath).ToLowerInvariant() } else { '' }
            if (-not $exe -and $file.BaseName -eq 'File Explorer') { $exe = 'explorer.exe' }
            [void]$items.Add([pscustomobject][ordered]@{
                name = $file.BaseName
                shortcut = $file.FullName
                exe = $exe
                icon = $icon
                running = $false
            })
        } catch { }
    }
    return @($items)
}

function Read-KomorebiState {
    $raw = (& $komorebic state 2>$null | Out-String)
    if ($LASTEXITCODE -ne 0 -or -not $raw.Trim()) { return $null }
    return ($raw | ConvertFrom-Json)
}

function Get-OpenWindows {
    $state = Read-KomorebiState
    if (-not $state) { return @() }
    $foreground = ([KomoBarNative]::GetForegroundWindow()).ToInt64()
    $items = New-Object System.Collections.ArrayList
    $iconCache = @{}
    $monitorIndex = 0
    foreach ($monitor in @($state.monitors.elements)) {
        $workspaceIndex = 0
        foreach ($workspace in @($monitor.workspaces.elements)) {
            $workspaceName = if ($workspace.name) { [string]$workspace.name } else { [string]($workspaceIndex + 1) }
            $windows = New-Object System.Collections.ArrayList

            foreach ($container in @($workspace.containers.elements)) {
                foreach ($win in @($container.windows.elements)) { [void]$windows.Add(@($win, $false)) }
            }
            foreach ($floating in @($workspace.floating_windows.elements)) {
                if ($floating.windows) {
                    foreach ($win in @($floating.windows.elements)) { [void]$windows.Add(@($win, $true)) }
                } else {
                    [void]$windows.Add(@($floating, $true))
                }
            }

            foreach ($entry in $windows) {
                $win = $entry[0]
                if (-not $win.hwnd) { continue }
                $exe = [string]$win.exe
                $iconKey = $exe.ToLowerInvariant()
                $iconSource = $null
                if ($exe -ieq 'ApplicationFrameHost.exe') {
                    $hostedPid = [KomoBarNative]::HostedCoreProcessId([IntPtr][long]$win.hwnd)
                    if ($hostedPid -gt 0) {
                        try {
                            $hostedProcess = Get-Process -Id $hostedPid -ErrorAction Stop
                            if ($hostedProcess.Path) {
                                # One cache entry per real UWP app, not per host exe.
                                $iconKey = $hostedProcess.Path.ToLowerInvariant()
                                $iconSource = $hostedProcess.Path
                            }
                        } catch { }
                    }
                }
                if (-not $iconCache.ContainsKey($iconKey)) {
                    $iconData = $null
                    try {
                        if (-not $iconSource) {
                            $procName = [IO.Path]::GetFileNameWithoutExtension($exe)
                            $proc = Get-Process -Name $procName -ErrorAction SilentlyContinue | Where-Object { $_.Path } | Select-Object -First 1
                            if ($proc) { $iconSource = $proc.Path }
                        }
                        if ($iconSource) { $iconData = Get-IconDataUrl $iconSource }
                    } catch { }
                    $iconCache[$iconKey] = $iconData
                }
                $title = if ($win.title) { [string]$win.title } else { $exe }
                [void]$items.Add([pscustomobject][ordered]@{
                    hwnd = [long]$win.hwnd
                    title = $title
                    exe = $exe
                    icon = $iconCache[$iconKey]
                    iconKey = $iconKey
                    workspace = $workspaceName
                    workspaceIndex = $workspaceIndex
                    floating = [bool]$entry[1]
                    focused = ([long]$win.hwnd -eq $foreground)
                })
            }
            $workspaceIndex++
        }
        $monitorIndex++
    }
    return @($items)
}

$script:winRtReady = $false
$script:winRtAwait = $null

function Initialize-WinRt {
    if ($script:winRtReady) { return }
    Add-Type -AssemblyName System.Runtime.WindowsRuntime
    $script:winRtAwait = [System.WindowsRuntimeSystemExtensions].GetMethods() |
        Where-Object { $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' } |
        Select-Object -First 1
    $script:winRtReady = $true
}

function Await-WinRt($operation, [Type]$type) {
    $task = $script:winRtAwait.MakeGenericMethod($type).Invoke($null, @($operation))
    [void]$task.Wait(10000)
    return $task.Result
}

function Get-RadioObject([string]$kind) {
    try {
        Initialize-WinRt
        [void][Windows.Devices.Radios.Radio, Windows.System.Devices, ContentType = WindowsRuntime]
        $radios = Await-WinRt ([Windows.Devices.Radios.Radio]::GetRadiosAsync()) ([System.Collections.Generic.IReadOnlyList[Windows.Devices.Radios.Radio]])
        if ($kind -eq 'WiFi') {
            return @($radios) | Where-Object { $_.Kind.ToString() -match 'WiFi|Wi-Fi' } | Select-Object -First 1
        }
        return @($radios) | Where-Object { $_.Kind.ToString() -eq $kind } | Select-Object -First 1
    } catch { return $null }
}

function Get-RadioState([string]$kind) {
    $radio = Get-RadioObject $kind
    if (-not $radio) { return [ordered]@{ present = $false; on = $false } }
    return [ordered]@{ present = $true; on = ($radio.State -eq 'On') }
}

function Set-RadioState([string]$kind, [bool]$on) {
    $radio = Get-RadioObject $kind
    if (-not $radio) { return [ordered]@{ present = $false; on = $false } }
    $target = if ($on) { [Windows.Devices.Radios.RadioState]::On } else { [Windows.Devices.Radios.RadioState]::Off }
    [void](Await-WinRt ($radio.SetStateAsync($target)) ([Windows.Devices.Radios.RadioAccessStatus]))
    Start-Sleep -Milliseconds 500
    return Get-RadioState $kind
}

function Get-BluetoothInfo([switch]$WithDevices) {
    $state = Get-RadioState 'Bluetooth'
    $result = [ordered]@{ present = [bool]$state.present; on = [bool]$state.on; devices = @() }
    if (-not $WithDevices -or -not $result.present -or -not $result.on) { return $result }
    $list = New-Object System.Collections.ArrayList
    try {
        Initialize-WinRt
        [void][Windows.Devices.Enumeration.DeviceInformation, Windows.Devices.Enumeration, ContentType = WindowsRuntime]
        [void][Windows.Devices.Bluetooth.BluetoothDevice, Windows.Devices.Bluetooth, ContentType = WindowsRuntime]
        $selector = [Windows.Devices.Bluetooth.BluetoothDevice]::GetDeviceSelectorFromPairingState($true)
        $infos = Await-WinRt ([Windows.Devices.Enumeration.DeviceInformation]::FindAllAsync($selector)) ([Windows.Devices.Enumeration.DeviceInformationCollection])
        foreach ($info in @($infos)) {
            try {
                $dev = Await-WinRt ([Windows.Devices.Bluetooth.BluetoothDevice]::FromIdAsync($info.Id)) ([Windows.Devices.Bluetooth.BluetoothDevice])
                if ($dev) {
                    [void]$list.Add([pscustomobject][ordered]@{
                        id = [string]$info.Id
                        name = if ($info.Name) { [string]$info.Name } else { 'Bluetooth device' }
                        connected = ($dev.ConnectionStatus.ToString() -eq 'Connected')
                    })
                }
            } catch { }
        }
    } catch { }
    $result.devices = @($list | Sort-Object @{ Expression = { if ($_.connected) { 0 } else { 1 } } }, @{ Expression = { $_.name } })
    return $result
}

function Get-WifiInfo {
    $radio = Get-RadioState 'WiFi'
    $result = [ordered]@{
        present = [bool]$radio.present
        on = [bool]$radio.on
        connected = $false
        ssid = ''
        signal = 0
        band = ''
        authentication = ''
        interface = ''
        ipv4 = ''
        networks = @()
    }
    $ifaceText = (& netsh.exe wlan show interfaces 2>&1 | Out-String)
    $values = @{}
    foreach ($line in ($ifaceText -split "`r?`n")) {
        if ($line -match '^\s*([^:]+?)\s*:\s*(.*?)\s*$') { $values[$Matches[1].Trim()] = $Matches[2].Trim() }
    }
    if ($values.ContainsKey('Name')) { $result.interface = $values['Name'] }
    if ($result.on -and $values['State'] -match '^connected$' -and $values['SSID']) {
        $result.connected = $true
        $result.ssid = $values['SSID']
        $result.signal = [int]($values['Signal'] -replace '\D', '')
        if ($values.ContainsKey('Band')) { $result.band = $values['Band'] }
        if ($values.ContainsKey('Authentication')) { $result.authentication = $values['Authentication'] }
        try {
            $ip = Get-NetIPAddress -InterfaceAlias $result.interface -AddressFamily IPv4 -ErrorAction SilentlyContinue |
                Where-Object { $_.IPAddress -notlike '169.254.*' } | Select-Object -First 1
            if ($ip) { $result.ipv4 = [string]$ip.IPAddress }
        } catch { }
    }
    if (-not $result.present -or -not $result.on) { return $result }

    $known = @{}
    $profilesText = (& netsh.exe wlan show profiles 2>&1 | Out-String)
    foreach ($line in ($profilesText -split "`r?`n")) {
        if ($line -match '^\s*All User Profile\s*:\s*(.+?)\s*$') { $known[$Matches[1].Trim()] = $true }
    }

    $networksText = (& netsh.exe wlan show networks mode=bssid interface="$($result.interface)" 2>&1 | Out-String)
    $bySsid = @{}
    $current = $null
    $bestSignal = 0
    $bestBand = ''
    $pendingSignal = 0
    $auth = ''
    $enc = ''
    foreach ($line in ($networksText -split "`r?`n")) {
        if ($line -match '^\s*SSID\s+\d+\s*:\s*(.*)$') {
            $current = $Matches[1].Trim()
            $bestSignal = 0; $bestBand = ''; $pendingSignal = 0; $auth = ''; $enc = 'None'
            continue
        }
        if (-not $current) { continue }
        if ($line -match '^\s*Authentication\s*:\s*(.*)$') { $auth = $Matches[1].Trim() }
        elseif ($line -match '^\s*Encryption\s*:\s*(.*)$') { $enc = $Matches[1].Trim() }
        elseif ($line -match '^\s*Signal\s*:\s*(\d+)%') { $pendingSignal = [int]$Matches[1] }
        elseif ($line -match '^\s*Band\s*:\s*(.*)$') {
            $band = $Matches[1].Trim()
            if ($pendingSignal -gt $bestSignal) {
                $bestSignal = $pendingSignal
                $bestBand = $band
                $bySsid[$current] = [pscustomobject][ordered]@{
                    ssid = $current
                    signal = $bestSignal
                    band = $bestBand
                    secured = ($enc -notmatch '^(None|Open)$')
                    authentication = $auth
                    known = $known.ContainsKey($current)
                    connected = ($current -eq $result.ssid)
                }
            }
            $pendingSignal = 0
        }
    }
    $result.networks = @($bySsid.Values | Where-Object { $_.ssid } |
        Sort-Object @{ Expression = { if ($_.connected) { 0 } elseif ($_.known) { 1 } else { 2 } } }, @{ Expression = { -$_.signal } })
    return $result
}

function Connect-Wifi([string]$NetworkSsid, [string]$NetworkPassword) {
    if (-not $NetworkSsid) { return [ordered]@{ ok = $false; error = 'SSID is required' } }
    $info = Get-WifiInfo
    $target = @($info.networks | Where-Object { $_.ssid -eq $NetworkSsid } | Select-Object -First 1)
    if ($target -and $target.connected) { return [ordered]@{ ok = $true; connected = $true } }
    if (-not $target) { return [ordered]@{ ok = $false; error = 'network is out of range' } }

    $tempProfile = $null
    try {
        if (-not $target.known) {
            if ($target.authentication -match 'Enterprise|802\.1X') {
                return [ordered]@{ ok = $false; error = 'enterprise networks are not supported in this panel' }
            }
            if ($target.secured -and -not $NetworkPassword) {
                return [ordered]@{ ok = $false; error = 'password required' }
            }
            $ssidXml = [System.Security.SecurityElement]::Escape($NetworkSsid)
            if ($target.secured) {
                $passwordXml = [System.Security.SecurityElement]::Escape($NetworkPassword)
                $authXml = if ($target.authentication -match 'WPA3') { 'WPA3SAE' } else { 'WPA2PSK' }
                $securityXml = @"
<authEncryption><authentication>$authXml</authentication><encryption>AES</encryption><useOneX>false</useOneX></authEncryption><sharedKey><keyType>passPhrase</keyType><protected>false</protected><keyMaterial>$passwordXml</keyMaterial></sharedKey>
"@
            } else {
                $securityXml = '<authEncryption><authentication>open</authentication><encryption>none</encryption><useOneX>false</useOneX></authEncryption>'
            }
            $xml = @"
<?xml version="1.0" encoding="UTF-8"?>
<WLANProfile xmlns="http://www.microsoft.com/networking/WLAN/profile/v1">
<name>$ssidXml</name>
<SSIDConfig><SSID><name>$ssidXml</name></SSID></SSIDConfig>
<connectionType>ESS</connectionType><connectionMode>auto</connectionMode>
<MSM><security>$securityXml</security></MSM>
</WLANProfile>
"@
            $tempProfile = Join-Path $env:TEMP ("komorebi-wifi-{0}.xml" -f ([guid]::NewGuid().ToString('N')))
            [IO.File]::WriteAllText($tempProfile, $xml, (New-Object Text.UTF8Encoding($false)))
            & netsh.exe wlan add profile "filename=$tempProfile" user=current 2>&1 | Out-Null
            if ($LASTEXITCODE -ne 0) { return [ordered]@{ ok = $false; error = 'Windows rejected the Wi-Fi profile' } }
        }
        $connectOut = (& netsh.exe wlan connect "name=$NetworkSsid" "ssid=$NetworkSsid" "interface=$($info.interface)" 2>&1 | Out-String)
        return [ordered]@{ ok = ($LASTEXITCODE -eq 0); message = $connectOut.Trim() }
    } catch {
        return [ordered]@{ ok = $false; error = $_.Exception.Message }
    } finally {
        if ($tempProfile -and (Test-Path -LiteralPath $tempProfile)) { Remove-Item -LiteralPath $tempProfile -Force -ErrorAction SilentlyContinue }
    }
}

function Set-DefaultAudioDevice([string]$id) {
    if (-not ('KomoAudioPolicy' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public class KomoAudioPolicy {
    [ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")] class MMDeviceEnumeratorCom { }
    [ComImport, Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IMMDeviceEnumerator {
        [PreserveSig] int EnumAudioEndpoints(int flow, int mask, out IntPtr devices);
        [PreserveSig] int GetDefaultAudioEndpoint(int flow, int role, out IMMDevice device);
    }
    [ComImport, Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IMMDevice {
        [PreserveSig] int Activate(ref Guid iid, int ctx, IntPtr p, [MarshalAs(UnmanagedType.IUnknown)] out object o);
        [PreserveSig] int OpenPropertyStore(int access, out IntPtr store);
        [PreserveSig] int GetId([MarshalAs(UnmanagedType.LPWStr)] out string id);
    }
    [ComImport, Guid("870AF99C-171D-4F9E-AF0D-E63DF40C2BC9")] class PolicyConfigCom { }
    [ComImport, Guid("F8679F50-850A-41CF-9C72-430F290290C8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IPolicyConfig {
        [PreserveSig] int GetMixFormat(IntPtr n, IntPtr f);
        [PreserveSig] int GetDeviceFormat(IntPtr n, int d, IntPtr f);
        [PreserveSig] int ResetDeviceFormat(IntPtr n);
        [PreserveSig] int SetDeviceFormat(IntPtr n, IntPtr e, IntPtr m);
        [PreserveSig] int GetProcessingPeriod(IntPtr n, int d, IntPtr p, IntPtr m);
        [PreserveSig] int SetProcessingPeriod(IntPtr n, IntPtr p);
        [PreserveSig] int GetShareMode(IntPtr n, IntPtr m);
        [PreserveSig] int SetShareMode(IntPtr n, IntPtr m);
        [PreserveSig] int GetPropertyValue(IntPtr n, int b, IntPtr k, IntPtr v);
        [PreserveSig] int SetPropertyValue(IntPtr n, int b, IntPtr k, IntPtr v);
        [PreserveSig] int SetDefaultEndpoint([MarshalAs(UnmanagedType.LPWStr)] string id, int role);
        [PreserveSig] int SetEndpointVisibility(IntPtr n, int v);
    }
    public static string DefaultId() {
        var en = (IMMDeviceEnumerator)new MMDeviceEnumeratorCom();
        IMMDevice dev; string id;
        if (en.GetDefaultAudioEndpoint(0, 1, out dev) != 0 || dev.GetId(out id) != 0) return null;
        return id;
    }
    public static void SetDefault(string id) {
        var pc = (IPolicyConfig)new PolicyConfigCom();
        for (int role = 0; role < 3; role++) {
            int hr = pc.SetDefaultEndpoint(id, role);
            if (hr != 0) throw new InvalidOperationException("SetDefaultEndpoint failed: 0x" + hr.ToString("X"));
        }
    }
}
'@
    }
    [KomoAudioPolicy]::SetDefault($id)
    return [KomoAudioPolicy]::DefaultId()
}

if ($Action -eq 'snapshot') {
    $windows = @(Get-OpenWindows)
    [ordered]@{ windows = $windows } | ConvertTo-Json -Depth 6 -Compress
    exit 0
}

if ($Action -eq 'workspace-snapshot') {
    # Emergency seed only: Zebar's native Komorebi provider reconnects after a
    # restart but does not push its initial state until the next notification.
    # Return the same workspace shape the widget normally reads from it.
    $state = Read-KomorebiState
    if (-not $state) {
        [ordered]@{ ok = $false; error = 'Komorebi state is unavailable' } | ConvertTo-Json -Compress
        exit 1
    }
    $focusedIndex = 0
    $focusedRaw = @(& $komorebic query focused-workspace-index 2>$null)
    if ($LASTEXITCODE -eq 0 -and $focusedRaw.Count -gt 0 -and ([string]$focusedRaw[0]).Trim() -match '^\d+$') {
        $focusedIndex = [int]([string]$focusedRaw[0]).Trim()
    }
    $monitors = @()
    foreach ($monitor in @($state.monitors.elements)) {
        $workspaces = @()
        foreach ($workspace in @($monitor.workspaces.elements)) {
            $tilingContainers = @()
            foreach ($container in @($workspace.containers.elements)) {
                $containerWindows = @()
                foreach ($win in @($container.windows.elements)) {
                    $containerWindows += [ordered]@{ hwnd = [long]$win.hwnd; title = [string]$win.title; exe = [string]$win.exe }
                }
                $tilingContainers += [ordered]@{ windows = $containerWindows }
            }
            $floatingWindows = @()
            if ($null -ne $workspace.floating_windows) {
                foreach ($floating in @($workspace.floating_windows.elements)) {
                    if ($null -ne $floating.windows -and $null -ne $floating.windows.elements) {
                        foreach ($win in @($floating.windows.elements)) {
                            $floatingWindows += [ordered]@{ hwnd = [long]$win.hwnd; title = [string]$win.title; exe = [string]$win.exe }
                        }
                    }
                    elseif ($floating.hwnd) {
                        $floatingWindows += [ordered]@{ hwnd = [long]$floating.hwnd; title = [string]$floating.title; exe = [string]$floating.exe }
                    }
                }
            }
            $monocleContainer = $null
            if ($null -ne $workspace.monocle_container) {
                $monocleWindows = @()
                foreach ($win in @($workspace.monocle_container.windows.elements)) {
                    $monocleWindows += [ordered]@{ hwnd = [long]$win.hwnd; title = [string]$win.title; exe = [string]$win.exe }
                }
                $monocleContainer = [ordered]@{ windows = $monocleWindows }
            }
            $maximizedWindow = $null
            if ($null -ne $workspace.maximized_window -and $workspace.maximized_window.hwnd) {
                $maximizedWindow = [ordered]@{ hwnd = [long]$workspace.maximized_window.hwnd; title = [string]$workspace.maximized_window.title; exe = [string]$workspace.maximized_window.exe }
            }
            $workspaces += [ordered]@{
                name = [string]$workspace.name
                tilingContainers = $tilingContainers
                floatingWindows = $floatingWindows
                monocleContainer = $monocleContainer
                maximizedWindow = $maximizedWindow
            }
        }
        $monitors += [ordered]@{ focusedWorkspaceIndex = $focusedIndex; workspaces = $workspaces }
    }
    [ordered]@{ currentMonitor = $monitors[0]; focusedMonitor = $monitors[0]; allMonitors = $monitors } |
        ConvertTo-Json -Depth 16 -Compress
    exit 0
}

if ($Action -eq 'bluetooth') {
    Get-BluetoothInfo | ConvertTo-Json -Depth 5 -Compress
    exit 0
}

if ($Action -eq 'bluetooth-devices') {
    Get-BluetoothInfo -WithDevices | ConvertTo-Json -Depth 5 -Compress
    exit 0
}

if ($Action -eq 'bluetooth-toggle') {
    $state = Get-RadioState 'Bluetooth'
    if (-not $state.present) { [ordered]@{ present = $false; on = $false; error = 'Bluetooth adapter not found' } | ConvertTo-Json -Compress; exit 0 }
    $changed = Set-RadioState 'Bluetooth' (-not $state.on)
    Start-Sleep -Milliseconds 700
    $info = Get-BluetoothInfo -WithDevices
    $info | ConvertTo-Json -Depth 5 -Compress
    exit 0
}

if ($Action -eq 'wifi-state') {
    Get-WifiInfo | ConvertTo-Json -Depth 6 -Compress
    exit 0
}

if ($Action -eq 'wifi-toggle') {
    $state = Get-RadioState 'WiFi'
    if (-not $state.present) { [ordered]@{ present = $false; on = $false; error = 'Wi-Fi adapter not found' } | ConvertTo-Json -Compress; exit 0 }
    [void](Set-RadioState 'WiFi' (-not $state.on))
    Start-Sleep -Milliseconds 900
    Get-WifiInfo | ConvertTo-Json -Depth 6 -Compress
    exit 0
}

if ($Action -eq 'wifi-connect') {
    Connect-Wifi $Ssid $Password | ConvertTo-Json -Depth 4 -Compress
    exit 0
}

if ($Action -eq 'focus-workspace') {
    if ($WorkspaceIndex -lt 0) { exit 1 }
    & $komorebic focus-workspace $WorkspaceIndex 2>$null | Out-Null
    exit $LASTEXITCODE
}

if ($Action -eq 'focus') {
    if ($Hwnd -le 0) { exit 1 }
    $state = Read-KomorebiState
    $targetWorkspace = $null
    if ($state) {
        $wi = 0
        foreach ($workspace in @($state.monitors.elements[0].workspaces.elements)) {
            $found = $false
            foreach ($container in @($workspace.containers.elements)) {
                foreach ($win in @($container.windows.elements)) { if ([long]$win.hwnd -eq $Hwnd) { $found = $true } }
            }
            foreach ($win in @($workspace.floating_windows.elements)) {
                $candidate = if ($win.windows) { $win.windows.elements[0] } else { $win }
                if ($candidate -and [long]$candidate.hwnd -eq $Hwnd) { $found = $true }
            }
            if ($found) { $targetWorkspace = $wi; break }
            $wi++
        }
        if ($targetWorkspace -ne $null) { & $komorebic focus-workspace $targetWorkspace 2>$null | Out-Null }
    }
    Start-Sleep -Milliseconds 160
    $handle = [IntPtr]$Hwnd
    if ([KomoBarNative]::IsIconic($handle)) { [void][KomoBarNative]::ShowWindow($handle, 9) }
    [KomoBarNative]::SwitchToThisWindow($handle, $true)
    [void][KomoBarNative]::BringWindowToTop($handle)
    [void][KomoBarNative]::SetForegroundWindow($handle)
    exit 0
}

if ($Action -eq 'launch-pinned') {
    $full = [IO.Path]::GetFullPath($Shortcut)
    $prefix = [IO.Path]::GetFullPath($pinDir).TrimEnd('\') + '\'
    if (-not $full.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) { throw 'Shortcut is outside the taskbar pins folder' }
    if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { throw 'Pinned shortcut not found' }
    Start-Process -FilePath $full
    exit 0
}

if ($Action -eq 'switch-language') {
    & (Join-Path $configDir 'Switch-InputLanguage.ps1')
    exit 0
}

if ($Action -eq 'audio-default') {
    if (-not $DeviceId) { [ordered]@{ ok = $false; error = 'DeviceId is required' } | ConvertTo-Json -Compress; exit 0 }
    try {
        $defaultId = Set-DefaultAudioDevice $DeviceId
        Start-Sleep -Milliseconds 350
        [ordered]@{ ok = $true; defaultId = $defaultId } | ConvertTo-Json -Compress
    } catch {
        [ordered]@{ ok = $false; error = $_.Exception.Message } | ConvertTo-Json -Compress
    }
    exit 0
}

if ($Action -eq 'battery-status') {
    # Fallback for the bar when Zebar's native battery provider does not recover
    # immediately after sleep. Windows PowerShell 5.1: CIM is available here.
    try {
        $battery = Get-CimInstance -ClassName Win32_Battery -ErrorAction Stop | Select-Object -First 1
        if (-not $battery -or $null -eq $battery.EstimatedChargeRemaining) {
            [ordered]@{ ok = $false; error = 'Battery not found' } | ConvertTo-Json -Compress
            exit 0
        }
        $status = [int]$battery.BatteryStatus
        $charging = $status -in 6, 7, 8, 9
        $full = $status -eq 3
        $state = if ($charging) { 'charging' } elseif ($full) { 'full' } else { 'discharging' }
        [ordered]@{
            ok = $true
            chargePercent = [double]$battery.EstimatedChargeRemaining
            isCharging = $charging
            state = $state
            source = 'windows-cim'
        } | ConvertTo-Json -Compress
    } catch {
        [ordered]@{ ok = $false; error = $_.Exception.Message } | ConvertTo-Json -Compress
    }
    exit 0
}

if ($Action -like 'power-*') {
    $shutdown = Join-Path $env:WINDIR 'System32\shutdown.exe'
    switch ($Action) {
        'power-lock' { [void][KomoBarNative]::LockWorkStation() }
        'power-sleep' { [void][KomoBarNative]::SetSuspendState($false, $true, $false) }
        'power-signout' { Start-Process -FilePath $shutdown -ArgumentList '/l' -WindowStyle Hidden }
        'power-restart' { Start-Process -FilePath $shutdown -ArgumentList @('/r', '/t', '0') -WindowStyle Hidden }
        'power-shutdown' { Start-Process -FilePath $shutdown -ArgumentList @('/s', '/t', '0') -WindowStyle Hidden }
    }
    [ordered]@{ ok = $true; action = $Action } | ConvertTo-Json -Compress
    exit 0
}

exit 1
