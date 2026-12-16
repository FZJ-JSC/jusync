<#
.SYNOPSIS
    Show how far the image build has got, as a percentage.

.DESCRIPTION
    Reads a `docker build --progress=plain` log (the file scripts/build.ps1
    writes) and derives:

      * the current Docker step              (#7 [pv-build 4/9] ...)
      * the compile fraction                 ([1234/15033])
      * an overall percentage                weighted: pre-compile 6%,
                                             compile 85%, install/pvtime 5%,
                                             runtime stage 4%
      * a rate and an ETA for the compile    from the timestamps BuildKit
                                             prints on every line

    The weights reflect wall time on this machine (~2 h total, of which the
    ninja step is ~85%). They are estimates, not measurements: the point is a
    stable number that only goes up.

.EXAMPLE
    .\scripts\progress.ps1
    .\scripts\progress.ps1 -Log C:\path\to\build.log -Watch
#>
[CmdletBinding()]
param(
    [string]$Log = (Join-Path $env:TEMP 'opencode\pv62-build.log'),
    [switch]$Watch
)

function Show-Progress {
    param([string]$Path)

    if (-not (Test-Path $Path)) { throw "no build log at $Path (has the build started?)" }
    $lines = Get-Content $Path -ErrorAction Stop
    if ($lines.Count -eq 0) { throw "build log is empty: $Path" }

    # Last completed / current Docker step.
    $step = $lines | Select-String -Pattern '^#\d+ \[([^\]]+)\]' | Select-Object -Last 1
    $stepName = if ($step) { $step.Matches[0].Groups[1].Value } else { '(loading)' }

    # Last finished step marker, e.g. "#9 DONE 0.0s".
    $lastDone = $lines | Select-String -Pattern '^#(\d+) DONE' | Select-Object -Last 1

    # Compile counters: "[1234/15033] Building CXX object ..." with BuildKit's
    # elapsed seconds in front ("#12 16.33 [89/15033] ...").
    $counters = $lines | Select-String -Pattern '^#\d+ ([\d.]+) \[(\d+)/(\d+)\]'
    $done = 0; $total = 0; $tFirst = $null; $tLast = $null; $nFirst = 0
    if ($counters.Count -gt 0) {
        $last = $counters[-1]
        $tLast = [double]$last.Matches[0].Groups[1].Value
        $done = [int]$last.Matches[0].Groups[2].Value
        $total = [int]$last.Matches[0].Groups[3].Value
        $first = $counters[0]
        $tFirst = [double]$first.Matches[0].Groups[1].Value
        $nFirst = [int]$first.Matches[0].Groups[2].Value
    }

    $hasError = $lines | Select-String -Pattern '^ERROR|CMake Error' | Select-Object -Last 1
    $finished = $lines | Select-String -Pattern 'naming to docker.io/library/paraview_anari_usd:6\.2-|writing image sha256' |
        Select-Object -Last 1

    # Weighted overall progress.
    $overall = 0.0
    if ($finished) { $overall = 100 }
    elseif ($stepName -like 'runtime*') { $overall = 96 }
    elseif ($total -gt 0) {
        $frac = [Math]::Min(1.0, $done / $total)
        $overall = 6 + (85 * $frac)
    }
    elseif ($stepName -match 'configure') { $overall = 5 }
    elseif ($stepName -match 'clone') { $overall = 2 }

    $bar = ('#' * [int][Math]::Round($overall / 2.5)).PadRight(40, '.')
    Write-Host ''
    Write-Host ("  [{0}] {1,5:N1}%" -f $bar, $overall) -ForegroundColor Green
    Write-Host ''
    Write-Host ("  step      {0}" -f $stepName)
    if ($total -gt 0) {
        $pct = 100.0 * $done / $total
        Write-Host ("  compile   {0:N0} / {1:N0} objects ({2:N1}%)" -f $done, $total, $pct)
        if ($tLast -gt $tFirst -and $done -gt $nFirst) {
            $rate = ($done - $nFirst) / ($tLast - $tFirst)      # objects per second
            $eta = ($total - $done) / $rate
            Write-Host ("  rate      {0:N1} objects/s, ETA {1:hh\:mm\:ss}" -f $rate, [TimeSpan]::FromSeconds($eta))
        }
    }

    if ($finished) { Write-Host '  STATUS    image written - build complete' -ForegroundColor Green }
    elseif ($hasError) { Write-Host "  STATUS    FAILED: $($hasError.Line.Trim())" -ForegroundColor Red }
    else { Write-Host '  STATUS    running' }
    Write-Host ''
}

if ($Watch) {
    while ($true) {
        Clear-Host
        try { Show-Progress -Path $Log } catch { Write-Host $_ }
        Start-Sleep -Seconds 10
    }
} else {
    Show-Progress -Path $Log
}
