<#
.SYNOPSIS
    Verify a paraview_anari_usd image without opening the desktop.

.DESCRIPTION
    Runs scripts/verify.sh inside the image. Every check is a fact about the
    image, so it is cheap to run after every build: version, ANARI module
    present and linked against libanari, the MR !13830 edits and the ANARI 0.16
    light port compiled in, libpvtime's hooks still resolvable, no /opt/pv61
    left in scripts, presets/examples/device intact.

    The one thing it cannot check is the reason the image exists - stepping
    fast-morph and watching the geometry move - which stays manual.

    The shell script is mounted rather than passed with `sh -c`: a multi-line
    argument loses its backslash escapes through Windows argv, which silently
    breaks printf and line continuations.

.EXAMPLE
    .\scripts\verify.ps1
    .\scripts\verify.ps1 -Image paraview_anari_usd:6.2-2026-11-10
#>
[CmdletBinding()]
param(
    [string]$Image = 'paraview_anari_usd:6.2'
)

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
$sh = Join-Path $repoRoot 'scripts/verify.sh'
if (-not (Test-Path $sh)) { throw "missing $sh" }

# Docker Desktop mounts Windows paths as-is; normalise to forward slashes.
$mount = (Resolve-Path $sh).Path -replace '\\', '/'

docker run --rm -v "${mount}:/verify.sh:ro" --entrypoint sh $Image /verify.sh
if ($LASTEXITCODE -ne 0) { throw "verification failed for $Image" }
