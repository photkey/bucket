<#
.SYNOPSIS
    Gracefully closes, then force-stops running processes locking a Scoop app directory.
.DESCRIPTION
    Intended to be invoked from a Scoop manifest's pre_uninstall hook during updates or uninstalls.
    Finds all processes executing from AppDir (including current/ and versioned subdirectories),
    their descendant child processes, and any parent Scoop shim wrapper processes, while never
    terminating the current PowerShell process or its ancestors.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateNotNullOrEmpty()]
    [string]$AppDir,

    [string]$AppName = (Split-Path -Path $AppDir -Leaf),

    [string]$ShimDir,

    [ValidateRange(0, 60000)]
    [int]$GracefulTimeoutMs = 3000,

    [ValidateRange(500, 60000)]
    [int]$ForceTimeoutMs = 5000
)

Set-StrictMode -Off

function Resolve-NormalizedPath {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return $null }
    try {
        if (Test-Path -LiteralPath $Path) {
            return (Resolve-Path -LiteralPath $Path -ErrorAction Stop).ProviderPath.TrimEnd('\')
        }
    } catch { }
    try {
        return [System.IO.Path]::GetFullPath($Path).TrimEnd('\')
    } catch {
        return $Path.TrimEnd('\')
    }
}

function Test-PathUnderDirectory {
    param(
        [string]$CandidatePath,
        [string]$DirectoryPrefix
    )
    if ([string]::IsNullOrWhiteSpace($CandidatePath) -or [string]::IsNullOrWhiteSpace($DirectoryPrefix)) {
        return $false
    }
    return $CandidatePath.StartsWith("$DirectoryPrefix\", [System.StringComparison]::OrdinalIgnoreCase)
}

function Get-SelfAncestorIdSet {
    param([object[]]$AllProcesses)

    $parentByPid = @{}
    foreach ($proc in $AllProcesses) {
        $parentByPid[[int]$proc.ProcessId] = [int]$proc.ParentProcessId
    }

    $ancestors = New-Object 'System.Collections.Generic.HashSet[int]'
    $currentPid = [int]$PID
    while ($currentPid -gt 0 -and $ancestors.Add($currentPid)) {
        if ($parentByPid.ContainsKey($currentPid)) {
            $currentPid = $parentByPid[$currentPid]
        } else {
            break
        }
    }
    return $ancestors
}

function Get-ProcessSnapshot {
    # Single CIM query gives ExecutablePath + ParentProcessId reliably without AccessDenied throws.
    return @(Get-CimInstance -ClassName Win32_Process -ErrorAction SilentlyContinue | Select-Object ProcessId, ParentProcessId, Name, ExecutablePath)
}

function Get-TargetAndShimPids {
    param(
        [object[]]$AllProcesses,
        [string]$NormalizedAppDir,
        [string]$NormalizedShimDir,
        [System.Collections.Generic.HashSet[int]]$ProtectedPids
    )

    $byPid = @{}
    $childrenByParent = @{}
    foreach ($proc in $AllProcesses) {
        $procId = [int]$proc.ProcessId
        $parentId = [int]$proc.ParentProcessId
        $byPid[$procId] = $proc
        if (-not $childrenByParent.ContainsKey($parentId)) {
            $childrenByParent[$parentId] = New-Object 'System.Collections.Generic.List[int]'
        }
        $childrenByParent[$parentId].Add($procId)
    }

    $targetPids = New-Object 'System.Collections.Generic.HashSet[int]'
    $queue = New-Object 'System.Collections.Generic.Queue[int]'

    foreach ($proc in $AllProcesses) {
        $procId = [int]$proc.ProcessId
        if ($ProtectedPids.Contains($procId)) { continue }
        if (Test-PathUnderDirectory -CandidatePath $proc.ExecutablePath -DirectoryPrefix $NormalizedAppDir) {
            if ($targetPids.Add($procId)) {
                $queue.Enqueue($procId)
            }
        }
    }

    # Include descendant processes spawned by app binaries (e.g., helper daemons/subprocesses).
    while ($queue.Count -gt 0) {
        $parentId = $queue.Dequeue()
        if ($childrenByParent.ContainsKey($parentId)) {
            foreach ($childId in $childrenByParent[$parentId]) {
                if (-not $ProtectedPids.Contains($childId) -and $targetPids.Add($childId)) {
                    $queue.Enqueue($childId)
                }
            }
        }
    }

    # Track direct parent Scoop shim wrappers so we can wait for them to exit before rm_shims runs.
    $shimPids = New-Object 'System.Collections.Generic.HashSet[int]'
    if ($NormalizedShimDir) {
        foreach ($procId in $targetPids) {
            if (-not $byPid.ContainsKey($procId)) { continue }
            $parentId = [int]$byPid[$procId].ParentProcessId
            if ($parentId -gt 0 -and -not $ProtectedPids.Contains($parentId) -and -not $targetPids.Contains($parentId)) {
                if ($byPid.ContainsKey($parentId)) {
                    $parentProc = $byPid[$parentId]
                    if (Test-PathUnderDirectory -CandidatePath $parentProc.ExecutablePath -DirectoryPrefix $NormalizedShimDir) {
                        [void]$shimPids.Add($parentId)
                    }
                }
            }
        }
    }

    return [PSCustomObject]@{
        TargetPids = @($targetPids)
        ShimPids   = @($shimPids)
        ByPid      = $byPid
    }
}

function Test-PidAlive {
    param([int]$ProcessId)
    try {
        $p = [System.Diagnostics.Process]::GetProcessById($ProcessId)
        return (-not $p.HasExited)
    } catch {
        return $false
    }
}

$normalizedAppDir = Resolve-NormalizedPath -Path $AppDir
if (-not $normalizedAppDir -or -not (Test-Path -LiteralPath $normalizedAppDir)) {
    return
}

if ([string]::IsNullOrWhiteSpace($ShimDir)) {
    # Infer <scoop_root>\shims from <scoop_root>\apps\<app>
    $appsDir = Split-Path -Path $normalizedAppDir -Parent
    if ($appsDir) {
        $scoopRoot = Split-Path -Path $appsDir -Parent
        if ($scoopRoot) {
            $candidateShimDir = Join-Path -Path $scoopRoot -ChildPath 'shims'
            if (Test-Path -LiteralPath $candidateShimDir) {
                $ShimDir = $candidateShimDir
            }
        }
    }
}
$normalizedShimDir = Resolve-NormalizedPath -Path $ShimDir

$snapshot = Get-ProcessSnapshot
$protectedPids = Get-SelfAncestorIdSet -AllProcesses $snapshot
$initial = Get-TargetAndShimPids -AllProcesses $snapshot -NormalizedAppDir $normalizedAppDir -NormalizedShimDir $normalizedShimDir -ProtectedPids $protectedPids

if ($initial.TargetPids.Count -eq 0) {
    return
}

$trackedShimPids = New-Object 'System.Collections.Generic.HashSet[int]'
foreach ($sPid in $initial.ShimPids) {
    [void]$trackedShimPids.Add($sPid)
}

$summary = ($initial.TargetPids | ForEach-Object {
    $info = $initial.ByPid[$_]
    if ($info) { "$($info.Name) (PID $_)" } else { "PID $_" }
}) -join ', '
Write-Host ""
Write-Host "Stopping running process(es) for '$AppName': $summary" -ForegroundColor Yellow

# Phase 1: Graceful shutdown via WM_CLOSE for GUI processes that own a main window.
$sentClose = $false
foreach ($targetPid in $initial.TargetPids) {
    try {
        $procObj = [System.Diagnostics.Process]::GetProcessById($targetPid)
        if (-not $procObj.HasExited -and $procObj.MainWindowHandle -ne [IntPtr]::Zero) {
            if ($procObj.CloseMainWindow()) {
                $sentClose = $true
            }
        }
    } catch { }
}

if ($sentClose -and $GracefulTimeoutMs -gt 0) {
    $graceTimer = [System.Diagnostics.Stopwatch]::StartNew()
    while ($graceTimer.ElapsedMilliseconds -lt $GracefulTimeoutMs) {
        $stillRunning = @($initial.TargetPids | Where-Object { Test-PidAlive -ProcessId $_ })
        if ($stillRunning.Count -eq 0) {
            break
        }
        Start-Sleep -Milliseconds 150
    }
}

# Phase 2: Force-terminate any remaining processes (including newly spawned children in AppDir).
$snapshot = Get-ProcessSnapshot
$remaining = Get-TargetAndShimPids -AllProcesses $snapshot -NormalizedAppDir $normalizedAppDir -NormalizedShimDir $normalizedShimDir -ProtectedPids $protectedPids
foreach ($sPid in $remaining.ShimPids) {
    [void]$trackedShimPids.Add($sPid)
}

$pidsToKill = New-Object 'System.Collections.Generic.HashSet[int]'
foreach ($targetPid in $initial.TargetPids) {
    if (Test-PidAlive -ProcessId $targetPid) {
        [void]$pidsToKill.Add($targetPid)
    }
}
foreach ($targetPid in $remaining.TargetPids) {
    [void]$pidsToKill.Add($targetPid)
}

if ($pidsToKill.Count -gt 0) {
    foreach ($killPid in $pidsToKill) {
        Stop-Process -Id $killPid -Force -ErrorAction SilentlyContinue
    }
}

# Phase 3: Wait for target processes and Scoop shim wrappers to finish exiting and release handles.
$forceTimer = [System.Diagnostics.Stopwatch]::StartNew()
$targetsClearedAt = $null
while ($forceTimer.ElapsedMilliseconds -lt $ForceTimeoutMs) {
    $snapshot = Get-ProcessSnapshot
    $aliveTargets = (Get-TargetAndShimPids -AllProcesses $snapshot -NormalizedAppDir $normalizedAppDir -NormalizedShimDir $normalizedShimDir -ProtectedPids $protectedPids).TargetPids
    $aliveTrackedTargets = @($pidsToKill | Where-Object { Test-PidAlive -ProcessId $_ })

    if ($aliveTargets.Count -eq 0 -and $aliveTrackedTargets.Count -eq 0) {
        if ($null -eq $targetsClearedAt) {
            $targetsClearedAt = $forceTimer.ElapsedMilliseconds
        }
        $aliveShims = @($trackedShimPids | Where-Object { Test-PidAlive -ProcessId $_ })
        if ($aliveShims.Count -eq 0) {
            break
        }
        # If a shim wrapper is still hanging 1s after its child exited, force-stop it too.
        if (($forceTimer.ElapsedMilliseconds - $targetsClearedAt) -ge 1000) {
            foreach ($sPid in $aliveShims) {
                Stop-Process -Id $sPid -Force -ErrorAction SilentlyContinue
            }
        }
    } else {
        foreach ($tPid in $aliveTargets) {
            Stop-Process -Id $tPid -Force -ErrorAction SilentlyContinue
        }
    }
    Start-Sleep -Milliseconds 100
}

# Allow Windows NTFS a brief moment to release image-section and directory locks.
Start-Sleep -Milliseconds 200

# Phase 4: Report clearly if any process could not be stopped (e.g., running elevated as Admin).
$finalSnapshot = Get-ProcessSnapshot
$stuck = Get-TargetAndShimPids -AllProcesses $finalSnapshot -NormalizedAppDir $normalizedAppDir -NormalizedShimDir $normalizedShimDir -ProtectedPids $protectedPids
if ($stuck.TargetPids.Count -gt 0) {
    $stuckSummary = ($stuck.TargetPids | ForEach-Object {
        $info = $stuck.ByPid[$_]
        if ($info) { "$($info.Name) (PID $_)" } else { "PID $_" }
    }) -join ', '
    Write-Warning "Could not terminate process(es) for '$AppName': $stuckSummary. Try running Scoop in an elevated terminal if the app was launched as Administrator."
} else {
    Write-Host "Stopped process(es) for '$AppName'." -ForegroundColor Green
}
