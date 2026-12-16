<#
.SYNOPSIS
  deBLOATazon - debloat Amazon Fire tablets over ADB. No root needed.

.DESCRIPTION
  Disables Amazon apps in tiers (safe, aggressive, chrome-only), can block
  Fire OS system updates, and writes an undo log for every change it makes.
  Nothing is uninstalled: every change can be reversed with the restore commands.

.EXAMPLE
  .\deBLOATazon.ps1 status
  .\deBLOATazon.ps1 debloat -Tier safe -DryRun
  .\deBLOATazon.ps1 debloat -Tier aggressive
  .\deBLOATazon.ps1 block-updates
  .\deBLOATazon.ps1 restore -LogFile .\backups\deBLOATazon-XXXX-20261216-120000.log
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidateSet('help', 'status', 'list', 'debloat', 'block-updates', 'unblock-updates', 'restore', 'restore-all')]
    [string]$Command = 'help',

    [ValidateSet('safe', 'aggressive', 'chrome-only')]
    [string]$Tier = 'safe',

    [string]$LogFile,
    [string]$Serial,
    [string]$AdbPath,
    [switch]$DryRun,
    [switch]$Yes
)

Set-StrictMode -Version 2
$ErrorActionPreference = 'Stop'

$Version = '1.0.0'
$Root = $PSScriptRoot
$PackageFile = Join-Path $Root 'packages.txt'
$BackupDir = Join-Path $Root 'backups'
$TierRank = @{ 'safe' = 1; 'aggressive' = 2; 'chrome-only' = 3 }
$UpdatePackages = @(
    'com.amazon.device.software.ota',
    'com.amazon.device.software.ota.override',
    'com.amazon.kindle.otter.oobe.forced.ota',
    'com.amazon.settings.systemupdates'
)
$UpdateServices = @('com.amazon.device.software.ota', 'com.amazon.device.software.ota.override')
$BackgroundOps = @('RUN_ANY_IN_BACKGROUND', 'RUN_IN_BACKGROUND')

$script:Adb = $null
$script:LogPath = $null

# ---------------------------------------------------------------- output ----

function Say([string]$m) { Write-Host $m }
function Say-Head([string]$m) { Write-Host ''; Write-Host $m -ForegroundColor Cyan }
function Say-Ok([string]$m) { Write-Host "  [ok]       $m" -ForegroundColor Green }
function Say-Skip([string]$m) { Write-Host "  [skip]     $m" -ForegroundColor DarkGray }
function Say-Blocked([string]$m) { Write-Host "  [blocked]  $m" -ForegroundColor Yellow }
function Say-Fail([string]$m) { Write-Host "  [failed]   $m" -ForegroundColor Red }
function Say-Plan([string]$m) { Write-Host "  [would]    $m" -ForegroundColor Magenta }

function Show-Help {
    Say "deBLOATazon $Version - debloat Amazon Fire tablets over ADB (no root)"
    Say ''
    Say 'Usage: .\deBLOATazon.ps1 <command> [options]'
    Say ''
    Say 'Commands:'
    Say '  status            Show the tablet, which listed apps are on or off, and the update block'
    Say '  list              Show every package in packages.txt by tier'
    Say '  debloat           Disable the apps in a tier (and the tiers below it)'
    Say '  block-updates     Stop Fire OS system updates (suspend + background limits)'
    Say '  unblock-updates   Turn Fire OS system updates back on'
    Say '  restore           Undo everything recorded in one undo log (-LogFile)'
    Say '  restore-all       Re-enable every listed app in a tier, log or no log'
    Say ''
    Say 'Options:'
    Say '  -Tier safe|aggressive|chrome-only   Default: safe'
    Say '  -DryRun        Show what would change, change nothing'
    Say '  -Yes           Do not ask for confirmation'
    Say '  -Serial X      Pick a device when more than one is connected'
    Say '  -AdbPath P     Path to adb.exe (default: .\platform-tools\adb.exe, then PATH)'
    Say '  -LogFile P     Undo log for restore'
}

# ------------------------------------------------------------------- adb ----

function Find-Adb {
    if ($AdbPath) {
        if (Test-Path $AdbPath) { return (Resolve-Path $AdbPath).Path }
        throw "adb not found at '$AdbPath'."
    }
    $local = Join-Path $Root 'platform-tools\adb.exe'
    if (Test-Path $local) { return $local }
    $cmd = Get-Command adb -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    throw ("adb was not found. Download Google's SDK Platform-Tools from " +
        "https://developer.android.com/tools/releases/platform-tools, extract it next to this script " +
        "(so platform-tools\adb.exe exists), put adb on your PATH, or pass -AdbPath.")
}

function Invoke-Adb {
    param([Parameter(ValueFromRemainingArguments = $true)][string[]]$AdbArgs)
    $all = @()
    if ($script:Serial) { $all += @('-s', $script:Serial) }
    $all += $AdbArgs
    $ErrorActionPreference = 'Continue'
    $out = & $script:Adb @all 2>&1 | ForEach-Object { "$_".TrimEnd("`r") }
    return @($out)
}

# Runs one command line on the tablet, with its errors folded into the output.
function Invoke-Shell([string]$CommandLine) {
    return @(Invoke-Adb shell "$CommandLine 2>&1")
}

function Select-Device {
    $lines = Invoke-Adb devices
    $devices = @($lines | Where-Object { $_ -match '^\S+\s+(device|unauthorized|offline|recovery|sideload)$' } | ForEach-Object {
            $p = $_ -split '\s+'
            [pscustomobject]@{ Serial = $p[0]; State = $p[1] }
        })
    if ($script:Serial) { $devices = @($devices | Where-Object { $_.Serial -eq $script:Serial }) }
    if ($devices.Count -eq 0) {
        throw ("No tablet found. Plug it in, unlock it, and turn on USB debugging " +
            "(Settings > Device Options > Developer Options > USB debugging).")
    }
    if ($devices.Count -gt 1) {
        throw ("More than one device is connected. Pick one with -Serial: " + (($devices | ForEach-Object { $_.Serial }) -join ', '))
    }
    $d = $devices[0]
    if ($d.State -eq 'unauthorized') {
        throw "The tablet has not allowed this computer yet. Unlock it, tap Allow on 'Allow USB debugging?', then run this again."
    }
    if ($d.State -ne 'device') { throw "The tablet is '$($d.State)'. Unplug it, plug it back in and try again." }
    $script:Serial = $d.Serial
}

function Get-Prop([string]$name) {
    return ((Invoke-Adb shell getprop $name) -join '').Trim()
}

function Get-DeviceInfo {
    return [pscustomobject]@{
        Serial       = $script:Serial
        Manufacturer = Get-Prop 'ro.product.manufacturer'
        Model        = Get-Prop 'ro.product.model'
        FireOS       = Get-Prop 'ro.build.version.name'
        Android      = Get-Prop 'ro.build.version.release'
    }
}

function Show-Device($info) {
    Say ("Device:  {0} {1}  (serial {2})" -f $info.Manufacturer, $info.Model, $info.Serial)
    Say ("System:  {0}  /  Android {1}" -f $info.FireOS, $info.Android)
}

function Assert-FireTablet($info) {
    if ($info.Manufacturer -notmatch 'Amazon') {
        Say ''
        Say "This does not look like an Amazon device (manufacturer: '$($info.Manufacturer)')."
        Confirm-Action 'deBLOATazon is made for Fire tablets. Continue anyway?'
    }
    elseif ($info.FireOS -notmatch 'Fire OS 8') {
        Say ''
        Say "Note: deBLOATazon was tested on Fire OS 8. This tablet reports '$($info.FireOS)'."
        Say 'It should still be safe (everything is reversible), but some packages may differ.'
    }
}

function Confirm-Action([string]$question) {
    if ($Yes) { return }
    Say ''
    $answer = Read-Host "$question Type YES to continue"
    if ($answer -cne 'YES') { Say 'Cancelled. Nothing was changed.'; exit 1 }
}

# -------------------------------------------------------------- packages ----

function Get-PackageList {
    if (-not (Test-Path $PackageFile)) { throw "packages.txt not found next to the script." }
    $list = @()
    foreach ($line in Get-Content $PackageFile) {
        $t = $line.Trim()
        if (-not $t -or $t.StartsWith('#')) { continue }
        $f = $t.Split('|')
        if ($f.Count -lt 3) { continue }
        $note = ''
        if ($f.Count -gt 3) { $note = $f[3].Trim() }
        $list += [pscustomobject]@{ Tier = $f[0].Trim(); Package = $f[1].Trim(); Name = $f[2].Trim(); Note = $note }
    }
    return $list
}

function Get-TierPackages([string]$tierName) {
    $max = $TierRank[$tierName]
    return @(Get-PackageList | Where-Object { $TierRank.ContainsKey($_.Tier) -and $TierRank[$_.Tier] -le $max })
}

function Get-PackageNames([string]$flags) {
    $set = @{}
    foreach ($l in Invoke-Shell "pm list packages $flags") {
        if ($l -match '^package:(\S+)') { $set[$Matches[1]] = $true }
    }
    return $set
}

function Get-States {
    return [pscustomobject]@{
        Installed = Get-PackageNames ''
        Disabled  = Get-PackageNames '-d'
    }
}

function Test-Suspended([string]$pkg) {
    $out = (Invoke-Adb shell "dumpsys package $pkg 2>/dev/null | grep -m1 -o 'suspended=[a-z]*'") -join ''
    return ($out -match 'suspended=true')
}

function Get-AppOp([string]$pkg, [string]$op) {
    $out = (Invoke-Shell "cmd appops get $pkg $op") -join ' '
    if ($out -match "${op}: (\w+)") { return $Matches[1] }
    return 'default'
}

function Get-Uid([string]$pkg) {
    $out = (Invoke-Shell "pm list packages -U $pkg") -join "`n"
    foreach ($l in $out -split "`n") {
        if ($l -match "^package:$([regex]::Escape($pkg)) uid:(\d+)") { return $Matches[1] }
    }
    return $null
}

function Get-UidSharers([string]$uid) {
    $names = @()
    foreach ($l in Invoke-Shell 'pm list packages -U') {
        if ($l -match "^package:(\S+) uid:$uid$") { $names += $Matches[1] }
    }
    return $names
}

function Get-RestrictedUids {
    $out = (Invoke-Shell 'cmd netpolicy list restrict-background-blacklist') -join ' '
    return @([regex]::Matches($out, '\d{4,}') | ForEach-Object { $_.Value })
}

# --------------------------------------------------------------- undo log ----

function Write-UndoLog([string]$entry) {
    if ($DryRun) { return }
    if (-not $script:LogPath) {
        if (-not (Test-Path $BackupDir)) { New-Item -ItemType Directory -Path $BackupDir | Out-Null }
        $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
        $script:LogPath = Join-Path $BackupDir ("deBLOATazon-{0}-{1}.log" -f $script:Serial, $stamp)
        $header = @(
            '# deBLOATazon undo log',
            "# created: $(Get-Date -Format 's')",
            "# device: $script:Serial",
            "# command: $Command $Tier",
            '# restore with: .\deBLOATazon.ps1 restore -LogFile <this file>   or   ./deBLOATazon.sh restore <this file>'
        )
        Set-Content -Path $script:LogPath -Value $header -Encoding ASCII
    }
    Add-Content -Path $script:LogPath -Value $entry -Encoding ASCII
}

function Show-LogPath {
    if ($script:LogPath) {
        Say ''
        Say "Undo log: $script:LogPath"
        Say "To reverse this run:  .\deBLOATazon.ps1 restore -LogFile `"$script:LogPath`""
    }
}

# --------------------------------------------------------------- commands ----

function Invoke-List {
    foreach ($t in @('safe', 'aggressive', 'chrome-only')) {
        Say-Head "== $t =="
        foreach ($p in Get-PackageList | Where-Object { $_.Tier -eq $t }) {
            $note = ''
            if ($p.Note) { $note = "  ($($p.Note))" }
            Say ("  {0,-48} {1}{2}" -f $p.Package, $p.Name, $note)
        }
    }
}

function Invoke-Status {
    $info = Get-DeviceInfo
    Show-Device $info
    $mem = ((Invoke-Adb shell 'grep MemAvailable /proc/meminfo') -join '') -replace '\D', ''
    if ($mem) { Say ("Memory:  {0:N0} MB available" -f ([int64]$mem / 1024)) }

    $states = Get-States
    foreach ($t in @('safe', 'aggressive', 'chrome-only')) {
        $pk = @(Get-PackageList | Where-Object { $_.Tier -eq $t })
        $off = @($pk | Where-Object { $states.Disabled.ContainsKey($_.Package) })
        $missing = @($pk | Where-Object { -not $states.Installed.ContainsKey($_.Package) })
        $on = @($pk | Where-Object { $states.Installed.ContainsKey($_.Package) -and -not $states.Disabled.ContainsKey($_.Package) })
        Say-Head ("== {0}: {1} off, {2} still on, {3} not on this tablet ==" -f $t, $off.Count, $on.Count, $missing.Count)
        foreach ($p in $on) {
            $note = ''
            if ($p.Note) { $note = "  ($($p.Note))" }
            Say ("  on   {0,-48} {1}{2}" -f $p.Package, $p.Name, $note)
        }
    }

    Say-Head '== Fire OS updates =='
    $blocked = $true
    foreach ($p in $UpdatePackages) {
        if (-not $states.Installed.ContainsKey($p)) { Say "  -    $p (not on this tablet)"; continue }
        if (Test-Suspended $p) { Say "  off  $p (suspended)" } else { Say "  on   $p"; $blocked = $false }
    }
    foreach ($s in $UpdateServices) {
        if (-not $states.Installed.ContainsKey($s)) { continue }
        Say ("  {0} background: {1}" -f $s, (Get-AppOp $s 'RUN_ANY_IN_BACKGROUND'))
    }
    $uid = Get-Uid $UpdateServices[0]
    if ($uid) {
        $r = (Get-RestrictedUids) -contains $uid
        Say ("  background data restricted for uid {0}: {1}" -f $uid, $(if ($r) { 'yes' } else { 'no' }))
    }
    if ($blocked) { Say '  => updates are blocked' } else { Say '  => updates are NOT blocked (run block-updates)' }
}

function Invoke-Debloat {
    $info = Get-DeviceInfo
    Show-Device $info
    Assert-FireTablet $info

    $states = Get-States
    $targets = Get-TierPackages $Tier
    $todo = @($targets | Where-Object { $states.Installed.ContainsKey($_.Package) -and -not $states.Disabled.ContainsKey($_.Package) })
    $already = @($targets | Where-Object { $states.Disabled.ContainsKey($_.Package) }).Count
    $missing = @($targets | Where-Object { -not $states.Installed.ContainsKey($_.Package) }).Count

    Say-Head "Tier '$Tier': $($todo.Count) to disable, $already already off, $missing not on this tablet"
    if ($todo.Count -eq 0) { Say 'Nothing to do.'; return }
    foreach ($p in $todo) {
        $note = ''
        if ($p.Note) { $note = "  ($($p.Note))" }
        Say ("  {0,-48} {1}{2}" -f $p.Package, $p.Name, $note)
    }

    if ($DryRun) { Say ''; Say 'Dry run: nothing was changed.'; return }
    Confirm-Action "Disable these $($todo.Count) apps? You can undo this later."

    $ok = 0; $blockedCount = 0; $failed = 0
    Say-Head 'Disabling...'
    foreach ($p in $todo) {
        $out = (Invoke-Shell "pm disable-user --user 0 $($p.Package)") -join ' '
        if ($out -match 'new state: disabled') {
            Write-UndoLog "disable $($p.Package)"
            Say-Ok "$($p.Name)  [$($p.Package)]"; $ok++
        }
        elseif ($out -match 'protected package') {
            Say-Blocked "$($p.Name)  [$($p.Package)] - Fire OS protects it"; $blockedCount++
        }
        else {
            Say-Fail "$($p.Name)  [$($p.Package)] - $(($out -split 'at com\.')[0].Trim())"; $failed++
        }
    }
    Say ''
    Say "Done: $ok disabled, $blockedCount blocked by Fire OS, $failed failed."
    Show-LogPath
    Say 'Restart the tablet to free the memory those apps were holding.'
}

function Invoke-BlockUpdates {
    $info = Get-DeviceInfo
    Show-Device $info
    Assert-FireTablet $info
    $states = Get-States

    $present = @($UpdatePackages | Where-Object { $states.Installed.ContainsKey($_) })
    if ($present.Count -eq 0) { Say 'No known Fire OS update packages on this tablet. Nothing to do.'; return }

    Say-Head 'Blocking Fire OS updates:'
    Say '  1. suspend the update apps'
    Say '  2. stop the update service running in the background'
    Say '  3. restrict its background data'
    Say 'You will stop getting Fire OS security fixes. Chrome and Play Store apps still update.'
    if (-not $DryRun) { Confirm-Action 'Block system updates?' }

    Say-Head 'Suspending update apps'
    foreach ($p in $present) {
        if (Test-Suspended $p) { Say-Skip "$p (already suspended)"; continue }
        if ($DryRun) { Say-Plan "suspend $p"; continue }
        $out = (Invoke-Shell "pm suspend --user 0 $p") -join ' '
        if ($out -match 'suspended state: true') { Write-UndoLog "suspend $p"; Say-Ok "suspended $p" }
        elseif ($out -match 'protected') { Say-Blocked "$p - Fire OS protects it" }
        else { Say-Fail "$p - $(($out -split 'at com\.')[0].Trim())" }
    }

    Say-Head 'Limiting background running'
    foreach ($s in $UpdateServices) {
        if (-not $states.Installed.ContainsKey($s)) { continue }
        foreach ($op in $BackgroundOps) {
            $prev = Get-AppOp $s $op
            if ($prev -eq 'ignore') { Say-Skip "$s $op (already ignore)"; continue }
            if ($DryRun) { Say-Plan "set $s $op to ignore (now $prev)"; continue }
            $out = (Invoke-Shell "cmd appops set $s $op ignore") -join ' '
            if ((Get-AppOp $s $op) -eq 'ignore') { Write-UndoLog "appops $s $op $prev"; Say-Ok "$s $op -> ignore" }
            else { Say-Fail "$s $op - $out" }
        }
    }

    Say-Head 'Restricting background data'
    $uid = Get-Uid $UpdateServices[0]
    if (-not $uid) { Say-Skip 'update service not found' }
    else {
        $sharers = @(Get-UidSharers $uid)
        $others = @($sharers | Where-Object { $UpdatePackages -notcontains $_ })
        if ($others.Count -gt 0) {
            Say-Skip "uid $uid is shared with other apps ($($others -join ', ')), leaving its data alone"
        }
        elseif ((Get-RestrictedUids) -contains $uid) { Say-Skip "uid $uid (already restricted)" }
        elseif ($DryRun) { Say-Plan "restrict background data for uid $uid ($($sharers -join ', '))" }
        else {
            Invoke-Shell "cmd netpolicy add restrict-background-blacklist $uid" | Out-Null
            if ((Get-RestrictedUids) -contains $uid) { Write-UndoLog "netpolicy $uid"; Say-Ok "background data restricted for uid $uid" }
            else { Say-Fail "could not restrict uid $uid" }
        }
    }

    if ($DryRun) { Say ''; Say 'Dry run: nothing was changed.' }
    Show-LogPath
}

function Invoke-UnblockUpdates {
    Show-Device (Get-DeviceInfo)
    if ($DryRun) { Say 'Dry run: would unsuspend the update apps, allow background running and remove the data restriction.'; return }
    Confirm-Action 'Turn Fire OS system updates back on?'
    $states = Get-States
    foreach ($p in $UpdatePackages) {
        if (-not $states.Installed.ContainsKey($p)) { continue }
        Invoke-Shell "pm unsuspend --user 0 $p" | Out-Null
        Say-Ok "unsuspended $p"
    }
    foreach ($s in $UpdateServices) {
        if (-not $states.Installed.ContainsKey($s)) { continue }
        foreach ($op in $BackgroundOps) { Invoke-Shell "cmd appops set $s $op default" | Out-Null }
        Say-Ok "$s background running allowed"
    }
    $uid = Get-Uid $UpdateServices[0]
    if ($uid) { Invoke-Shell "cmd netpolicy remove restrict-background-blacklist $uid" | Out-Null; Say-Ok "background data allowed for uid $uid" }
    Say 'Fire OS updates are back on.'
}

function Invoke-Restore {
    if (-not $LogFile) { throw 'restore needs -LogFile <path to an undo log in .\backups>.' }
    if (-not (Test-Path $LogFile)) { throw "Undo log not found: $LogFile" }
    Show-Device (Get-DeviceInfo)
    $entries = @(Get-Content $LogFile | ForEach-Object { $_.Trim() } | Where-Object { $_ -and -not $_.StartsWith('#') })
    [array]::Reverse($entries)
    Say-Head "Undo log has $($entries.Count) changes:"
    foreach ($e in $entries) { Say "  undo: $e" }
    if ($DryRun) { Say ''; Say 'Dry run: nothing was changed.'; return }
    Confirm-Action 'Reverse these changes?'
    foreach ($e in $entries) {
        $f = $e -split '\s+'
        switch ($f[0]) {
            'disable' { Invoke-Shell "pm enable --user 0 $($f[1])" | Out-Null; Say-Ok "enabled $($f[1])" }
            'suspend' { Invoke-Shell "pm unsuspend --user 0 $($f[1])" | Out-Null; Say-Ok "unsuspended $($f[1])" }
            'appops' { Invoke-Shell "cmd appops set $($f[1]) $($f[2]) $($f[3])" | Out-Null; Say-Ok "$($f[1]) $($f[2]) -> $($f[3])" }
            'netpolicy' { Invoke-Shell "cmd netpolicy remove restrict-background-blacklist $($f[1])" | Out-Null; Say-Ok "background data allowed for uid $($f[1])" }
            default { Say-Skip "unknown entry: $e" }
        }
    }
    Say 'Restore finished. Restart the tablet to be safe.'
}

function Invoke-RestoreAll {
    Show-Device (Get-DeviceInfo)
    $states = Get-States
    $targets = @(Get-TierPackages $Tier | Where-Object { $states.Disabled.ContainsKey($_.Package) })
    Say-Head "Tier '$Tier': $($targets.Count) listed apps are disabled"
    foreach ($p in $targets) { Say ("  {0,-48} {1}" -f $p.Package, $p.Name) }
    if ($targets.Count -eq 0) { Say 'Nothing to do.'; return }
    if ($DryRun) { Say ''; Say 'Dry run: nothing was changed.'; return }
    Confirm-Action "Re-enable these $($targets.Count) apps?"
    foreach ($p in $targets) { Invoke-Shell "pm enable --user 0 $($p.Package)" | Out-Null; Say-Ok "enabled $($p.Name)" }
    Say 'Done. Restart the tablet to be safe.'
}

# ------------------------------------------------------------------- main ----

try {
    if ($Command -eq 'help') { Show-Help; exit 0 }
    if ($Command -eq 'list') { Invoke-List; exit 0 }

    $script:Adb = Find-Adb
    Invoke-Adb start-server | Out-Null
    Select-Device

    switch ($Command) {
        'status' { Invoke-Status }
        'debloat' { Invoke-Debloat }
        'block-updates' { Invoke-BlockUpdates }
        'unblock-updates' { Invoke-UnblockUpdates }
        'restore' { Invoke-Restore }
        'restore-all' { Invoke-RestoreAll }
    }
}
catch {
    Write-Host ''
    Write-Host "Error: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
