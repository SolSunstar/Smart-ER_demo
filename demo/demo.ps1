# Smart-ER Phase 5E: run from any directory; Windows PowerShell 5.1+.
[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)] [ValidateSet('Relay','Deploy','Watch','Check','Checkpoint')] [string]$Action,
    [ValidateSet('Lan','Usb')] [string]$Mode = 'Lan',
    [string]$RelayHost = '',
    [string]$WebhookUrl = '',
    [switch]$ExternalWebhook,
    [switch]$OnlineMaps,
    [string]$DeviceSerial = ''
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$config = Get-Content -Raw (Join-Path $PSScriptRoot 'config.json') | ConvertFrom-Json
$devices = @($config.devices)
$port = 8765 # Existing relay, native monitor and ADB fallback use this port.
$package = 'com.example.smart_er_demo'

function Get-Adb {
    $command = Get-Command adb -ErrorAction SilentlyContinue
    if ($command) { return $command.Source }
    foreach ($sdk in @($env:ANDROID_HOME, $env:ANDROID_SDK_ROOT, "$env:LOCALAPPDATA\Android\Sdk")) {
        if ($sdk) {
            $candidate = Join-Path $sdk 'platform-tools\adb.exe'
            if (Test-Path $candidate) { return $candidate }
        }
    }
    throw 'ADB not found. Check flutter doctor -v and Android SDK installation.'
}
function Assert-Exit([string]$operation) {
    if ($LASTEXITCODE -ne 0) { throw "$operation failed (exit $LASTEXITCODE)." }
}
function Get-RelayUrl {
    if ($Mode -eq 'Usb') { return "http://127.0.0.1:$port" }
    $address = $RelayHost
    if (-not $address) { $address = [string]$config.relayHost }
    # Require a private IPv4 literal, matching the native debug monitor's restrictions.
    $parts = $address.Split('.')
    if ($parts.Count -ne 4 -or @($parts | Where-Object { $_ -notmatch '^(0|[1-9][0-9]{0,2})$' -or [int]$_ -gt 255 }).Count -ne 0) {
        throw 'Set relayHost in demo/config.json or pass -RelayHost with your PC private IPv4 address.'
    }
    $a = [int]$parts[0]; $b = [int]$parts[1]
    if (-not ($a -eq 10 -or ($a -eq 172 -and $b -ge 16 -and $b -le 31) -or ($a -eq 192 -and $b -eq 168))) {
        throw 'LAN relay must use a private IPv4 address (10/8, 172.16/12, 192.168/16).'
    }
    return "http://${address}:$port"
}
function Assert-Devices($adb) {
    foreach ($device in $devices) {
        $state = @(& $adb -s $device.serial get-state)
        Assert-Exit "ADB check for $($device.name)"
        if (($state -join '').Trim() -ne 'device') { throw "$($device.name) is not connected and authorized." }
    }
}
# Fail deployment early if the relay is unreachable or its protocol is stale.
function Assert-Relay([string]$url) {
    try { $health = Invoke-RestMethod -Uri "$url/health" -TimeoutSec 5 }
    catch { throw "Relay unavailable at $url/health. Start Relay and check your LAN IP/firewall. $($_.Exception.Message)" }
    if ($health.status -ne 'ready') { throw 'Unexpected relay health response.' }
    if ($health.relayProtocol -ne 'phase7-demo-v1') {
        throw 'Outdated relay. Stop the running Python relay with Ctrl+C, then start .\demo\demo.ps1 -Action Relay again before deployment.'
    }
    Write-Host "Relay ready: $url [$($health.relayProtocol)]"
}
if ($devices.Count -ne 3 -or @($devices.serial | Select-Object -Unique).Count -ne 3 -or
    @($devices | Where-Object { $_.role -ceq 'Driver' -and -not $_.riderToken }).Count -ne 1 -or
    @($devices | Where-Object { $_.role -ceq 'Rider' -and $_.riderToken -ceq 'R-001' }).Count -ne 1 -or
    @($devices | Where-Object { $_.role -ceq 'Rider' -and $_.riderToken -ceq 'R-002' }).Count -ne 1 -or
    @($devices | Where-Object { $_.serial -notmatch '^[A-Za-z0-9._:-]+$' }).Count -ne 0) {
    throw 'config.json must contain one Driver, one R-001 Rider, one R-002 Rider and distinct valid ADB serials.'
}
# Validate the full role configuration before optionally selecting one device.
if ($DeviceSerial) {
    if ($Action -ne 'Deploy') { throw '-DeviceSerial is supported only with -Action Deploy.' }
    $devices = @($devices | Where-Object { $_.serial -ceq $DeviceSerial })
    if ($devices.Count -ne 1) { throw "Unknown configured device serial: $DeviceSerial" }
}
Push-Location $root
try {
    switch ($Action) {
        'Relay' {
            $python = Get-Command py -ErrorAction SilentlyContinue
            if (-not $python) { $python = Get-Command python -ErrorAction Stop }
            $relayArgs = @('relay/server.py')
            if ($Mode -eq 'Lan') {
                $relayUrl = Get-RelayUrl
                Write-Host "Phone relay URL: $relayUrl"
                Write-Warning 'Demo only: unauthenticated HTTP on a trusted private LAN. Do not port-forward or expose to the internet.'
                $relayArgs += '--lan'
            }
            & $python.Source @relayArgs
            Assert-Exit 'Relay'
        }
        'Check' {
            Assert-Relay (Get-RelayUrl)
            $adb = Get-Adb
            Assert-Devices $adb
            Write-Host 'All configured USB devices are authorized. For LAN, also visit /health on each phone.'
        }
        'Watch' {
            & (Join-Path $root 'relay/connect_phones.ps1') -Watch -Serials @($devices.serial)
        }
        # Each APK embeds its role, rider token and relay URL at build time.
        # Build/install sequentially so the role-specific APK cannot be mixed up.
        'Deploy' {
            $relayUrl = Get-RelayUrl
            Assert-Relay $relayUrl
            $adb = Get-Adb
            Assert-Devices $adb
            $flutter = (Get-Command flutter -ErrorAction Stop).Source
            if ($ExternalWebhook -or $WebhookUrl) {
                if (-not $WebhookUrl) { $WebhookUrl = $env:SMART_ER_WEBHOOK_URL }
                if (-not $WebhookUrl) { $WebhookUrl = Read-Host 'Paste the current HTTPS submission URL' }
                $parsed = $null
                if (-not [Uri]::TryCreate($WebhookUrl.Trim(), [UriKind]::Absolute, [ref]$parsed) -or
                    $parsed.Scheme -ne 'https' -or -not $parsed.Host -or $parsed.UserInfo -or $parsed.Fragment) {
                    throw 'A valid HTTPS submission URL without credentials or fragment is required.'
                }
                $WebhookUrl = $WebhookUrl.Trim()
                Write-Host 'External submission mode (internet required).'
            } else {
                try { $receiver = Invoke-RestMethod -Uri "$relayUrl/demo/receiver-health" -TimeoutSec 5 }
                catch { throw 'Local receiver unavailable. Restart the updated relay before deploying.' }
                if ($receiver.status -ne 'ready' -or $receiver.receiver -ne 'local-v1') {
                    throw 'Unexpected local receiver version. Restart the updated relay.'
                }
                $WebhookUrl = "$relayUrl/demo/submissions"
                Write-Host 'Offline submission mode. Laptop dashboard: http://127.0.0.1:8765/demo/dashboard'
            }
            $onlineMapsValue = if ($OnlineMaps) { 'true' } else { 'false' }
            if ($Mode -eq 'Usb') {
                & (Join-Path $root 'relay/connect_phones.ps1') -Serials @($devices.serial)
            }
            Write-Host 'Stop any flutter run sessions before deployment. Builds/installations run sequentially.'
            $apk = Join-Path $root 'build/app/outputs/flutter-apk/app-debug.apk'
            foreach ($device in $devices) {
                Write-Host "Building $($device.name) ($($device.role) $($device.riderToken))"
                $buildArgs = @('build','apk','--debug',
                    "--dart-define=DEMO_DEVICE_ROLE=$($device.role)",
                    "--dart-define=DEMO_RELAY_URL=$relayUrl",
                    "--dart-define=HANDSHAKE_SERVER_URL=$WebhookUrl",
                    "--dart-define=DEMO_ONLINE_MAPS=$onlineMapsValue",
                    '--dart-define=DEMO_INJECT_GATT_133=false')
                if ($device.role -ceq 'Rider') { $buildArgs += "--dart-define=DEMO_RIDER_TOKEN=$($device.riderToken)" }
                if (Test-Path $apk) { Remove-Item -LiteralPath $apk -Force }
                & $flutter @buildArgs
                Assert-Exit "Flutter build for $($device.name)"
                if (-not (Test-Path $apk)) { throw 'Expected debug APK was not produced.' }
                & $adb -s $device.serial install -r $apk
                Assert-Exit "APK install for $($device.name)"
            }
            foreach ($device in $devices) {
                & $adb -s $device.serial shell am force-stop $package
                Assert-Exit "Stop old app for $($device.name)"
                & $adb -s $device.serial shell am start -n "$package/.MainActivity"
                Assert-Exit "Launch for $($device.name)"
            }
            Write-Host "Installed and launched $($devices.Count) configured app(s). No Flutter debug sessions to detach."
            Write-Host 'Verify roles, locations, notification monitoring and relay status on each phone. In LAN mode, unplug USB after checks.'
        }
        'Checkpoint' {
            # Capture the actual desktop source, not generated APKs or a reconstructed copy.
            $archive = Join-Path (Split-Path -Parent $root) ("smart_er_phase6_checkpoint_{0}.zip" -f (Get-Date -Format 'yyyyMMdd_HHmmss'))
            if (Test-Path $archive) { throw 'Checkpoint already exists; rerun in a moment.' }
            $inputs = @('lib','relay','test','android','demo','pubspec.yaml','pubspec.lock','analysis_options.yaml','.metadata','.gitignore','README.md','assets','fonts') | Where-Object { Test-Path $_ }
            $tar = (Get-Command tar.exe -ErrorAction Stop).Source
            $tarArgs = @('-a','-cf',$archive,'--exclude=__pycache__','--exclude=*.pyc','--exclude=android/.gradle','--exclude=android/.kotlin','--exclude=android/app/build','--exclude=android/local.properties','--exclude=*.jks','--exclude=*.keystore','--exclude=key.properties','--exclude=*.log','--exclude=.env','--exclude=.env.*') + @($inputs)
            & $tar @tarArgs
            Assert-Exit 'Checkpoint archive'
            & $tar -tf $archive | Out-Null
            Assert-Exit 'Checkpoint archive verification'
            Write-Host "Checkpoint saved: $archive"
            Write-Host 'Android source checkpoint; keep private, review contents before sharing. It excludes generated output and local SDK configuration.'
        }
    }
}
finally { Pop-Location }
