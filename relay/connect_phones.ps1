# One-shot mapping check by default. Add -Watch to restore missing mappings.
[CmdletBinding()]
param(
    [switch]$Watch,
    [ValidateRange(2, 60)] [int]$IntervalSeconds = 3,
    [string[]]$Serials = @('DRIVER_DEVICE_SERIAL', 'RIDER1_DEVICE_SERIAL', 'RIDER2_DEVICE_SERIAL')
)
$ErrorActionPreference = 'Stop'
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
