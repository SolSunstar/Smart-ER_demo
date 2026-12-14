# One-shot mapping check by default. Add -Watch to restore missing mappings.
[CmdletBinding()]
param(
    [switch]$Watch,
    [ValidateRange(2, 60)] [int]$IntervalSeconds = 3,
    [string[]]$Serials = @()
)
$ErrorActionPreference = 'Stop'

# Personal ADB identifiers are intentionally excluded from the public source.
# Explicit -Serials (including single-device deployment) takes precedence.
if ($Serials.Count -eq 0) {
    $configPath = Join-Path (Split-Path -Parent $PSScriptRoot) 'demo/config.json'
    if (-not (Test-Path -LiteralPath $configPath -PathType Leaf)) {
        throw 'Create demo/config.json from demo/config.example.json and enter your own device serials.'
    }
    $config = Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json
    $Serials = @($config.devices | ForEach-Object { [string]$_.serial })
}
if ($Serials.Count -eq 0 -or @($Serials | Where-Object {
        $_ -notmatch '^[A-Za-z0-9._:-]+$' -or $_ -like 'YOUR_*_ADB_SERIAL'
    }).Count -ne 0 -or @($Serials | Select-Object -Unique).Count -ne $Serials.Count) {
    throw 'Supply distinct, valid ADB serials in demo/config.json or via -Serials.'
}
$adbCommand = Get-Command adb -ErrorAction SilentlyContinue
if ($adbCommand) { $adb = $adbCommand.Source }
else {
    $roots = @($env:ANDROID_HOME, $env:ANDROID_SDK_ROOT, "$env:LOCALAPPDATA\Android\Sdk") | Where-Object { $_ }
    $adb = $null
    foreach ($root in $roots) {
        $candidate = Join-Path $root 'platform-tools\adb.exe'
        if (Test-Path $candidate) { $adb = $candidate; break }
    }
    if (-not $adb) { throw 'ADB not found. Run flutter doctor -v to locate Android SDK.' }
}

$mappingPattern = '^\s*(?:\S+\s+)?tcp:8765\s+tcp:8765\s*$'

# USB fallback maps the phone’s local port to the laptop/desktop relay.
# LAN mode does not require this ADB reverse mapping.
function Ensure-RelayMapping([string]$serial) {
    try {
        $lines = @(& $adb -s $serial reverse --list 2>&1)
        if ($LASTEXITCODE -ne 0) { return 'unavailable' }
        if ($lines -match $mappingPattern) { return 'ready' }

        # Restore only the missing or incorrect mapping. Leave other ports alone.
        $null = & $adb -s $serial reverse tcp:8765 tcp:8765 2>&1
        if ($LASTEXITCODE -ne 0) { return 'unavailable' }
        $lines = @(& $adb -s $serial reverse --list 2>&1)
        if ($LASTEXITCODE -ne 0 -or -not ($lines -match $mappingPattern)) {
            return 'unavailable'
        }
        return 'restored'
    }
    catch { return 'unavailable' }
}

$last = @{}
if ($Watch) { Write-Host "Watching USB relay mappings every $IntervalSeconds seconds. Ctrl+C to stop." }
do {
    $failed = @()
    foreach ($serial in $serials) {
        $result = Ensure-RelayMapping $serial
        if ($result -eq 'unavailable') {
            $failed += $serial
            if ($last[$serial] -ne 'unavailable') {
                Write-Warning "Relay mapping unavailable: $serial (check USB and device authorization)."
            }
            $last[$serial] = 'unavailable'
        }
        else {
            if ($result -eq 'restored') {
                Write-Host "$(Get-Date -Format HH:mm:ss) Restored relay mapping: $serial"
            }
            elseif ($last[$serial] -ne 'ready') {
                Write-Host "Connected relay: $serial"
            }
            $last[$serial] = 'ready'
        }
    }
    if ($Watch) { Start-Sleep -Seconds $IntervalSeconds }
} while ($Watch)
if ($failed.Count -gt 0) { throw "ADB reverse unavailable for: $($failed -join ', ')" }
