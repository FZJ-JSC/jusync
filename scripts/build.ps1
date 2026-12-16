<#
.SYNOPSIS
    Build paraview_anari_usd from this repo.

.DESCRIPTION
    Wraps `docker build` and owns the tag scheme:

        1st build today   6.2-2026-11-10
        2nd build today   6.2-2026-11-10-r2
        3rd build today   6.2-2026-11-10-r3
        always            6.2                       (moving alias)
        optional          latest

    A new build is a new image. Running a container never changes a tag.

.EXAMPLE
    .\scripts\build.ps1
    .\scripts\build.ps1 -Jobs 12 -NoCache -Push
    .\scripts\build.ps1 -Tag 6.2-test -DryRun
    .\scripts\build.ps1 -Inherit -Base some/old:tag   # legacy recipe only
#>
[CmdletBinding()]
param(
    [string]$RepoName  = 'paraview_anari_usd',
    [string]$Tag,
    [string]$Base      = '',
    [string]$PVVersion = 'v6.2.0',
    [int]   $Jobs      = 8,
    [switch]$Inherit,
    [string]$UsdCommit,
    [string]$AnariCommit,
    [string]$AnariUsdCommit,
    [switch]$NoCache,
    [switch]$UsePython,
    [switch]$DropPV61,
    [switch]$ApplyVtkPatchOff,
    [switch]$Push,
    [switch]$Latest,
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
Push-Location $repoRoot
try {
    if (-not $Tag) {
        $date  = Get-Date -Format 'yyyy-MM-dd'
        $base  = "6.2-$date"
        $taken = @()
        try {
            $taken = @(docker image ls $RepoName --format '{{.Tag}}' 2>$null)
        } catch { $taken = @() }
        if ($taken -contains $base) {
            $n = 2
            while ($taken -contains "$base-r$n") { $n++ }
            $Tag = "$base-r$n"
        } else {
            $Tag = $base
        }
    }

    $created = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    $tags = @("${RepoName}:$Tag", "${RepoName}:6.2")
    if ($Latest) { $tags += "${RepoName}:latest" }

    if ($Inherit -and -not $Base) {
        throw '-Inherit needs -Base <image:tag> (the legacy recipe only); the default build is from scratch.'
    }
    $argv = @(
        'build',
        '-f', $(if ($Inherit) { 'docker/Dockerfile' } else { 'docker/Dockerfile.scratch' }),
        '--build-arg', "PV_VERSION=$PVVersion",
        '--build-arg', "JOBS=$Jobs",
        '--build-arg', "IMAGE_TAG=$Tag",
        '--build-arg', "IMAGE_CREATED=$created",
        '--build-arg', "PV_USE_PYTHON=$(if ($UsePython) { 'ON' } else { 'OFF' })",
        '--build-arg', "APPLY_VTK_PATCH=$(if ($ApplyVtkPatchOff) { 0 } else { 1 })"
    )
    # Only the legacy recipe inherits a base image and can drop /opt/pv61.
    if ($Inherit) {
        $argv += @(
            '--build-arg', "BASE=$Base",
            '--build-arg', "KEEP_PV61=$(if ($DropPV61) { 0 } else { 1 })"
        )
    }
    if ($UsdCommit)      { $argv += @('--build-arg', "USD_COMMIT=$UsdCommit") }
    if ($AnariCommit)    { $argv += @('--build-arg', "ANARI_COMMIT=$AnariCommit") }
    if ($AnariUsdCommit) { $argv += @('--build-arg', "ANARI_USD_COMMIT=$AnariUsdCommit") }
    if ($NoCache) { $argv += '--no-cache' }
    foreach ($t in $tags) { $argv += @('-t', $t) }
    $argv += '.'

    Write-Host "image   : $($tags -join ', ')"
    if ($Inherit) { Write-Host "recipe  : docker/Dockerfile (LEGACY, inherits $Base)" }
    else          { Write-Host "recipe  : docker/Dockerfile.scratch (ubuntu:24.04, nothing inherited)" }
    Write-Host "paraview: $PVVersion"
    Write-Host "jobs    : $Jobs"
    Write-Host "created : $created"
    Write-Host ''

    if ($DryRun) {
        Write-Host "docker $($argv -join ' ')"
        return
    }

    $sw = [Diagnostics.Stopwatch]::StartNew()
    & docker @argv
    if ($LASTEXITCODE -ne 0) { throw "docker build failed (exit $LASTEXITCODE)" }
    $sw.Stop()

    Write-Host ''
    Write-Host ("built {0} in {1:hh\:mm\:ss}" -f $Tag, $sw.Elapsed)
    Write-Host 'next:'
    Write-Host "  docker compose up -d            # noVNC on http://localhost:6080/vnc.html"
    Write-Host "  docker run --rm --entrypoint sh ${RepoName}:$Tag -c 'paraview --version'"
    Write-Host "  .\scripts\push.ps1 -Tag $Tag"

    if ($Push) {
        & "$PSScriptRoot\push.ps1" -Tag $Tag -Source $RepoName
    }
}
finally {
    Pop-Location
}
