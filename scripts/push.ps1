<#
.SYNOPSIS
    Push a paraview_anari_usd build to Docker Hub.

.DESCRIPTION
    Pushes the immutable build tag and moves the 6.2 alias. Never pushes
    `latest` unless -Latest is given: a floating tag that silently follows
    every build is how the 6.0.9 label ended up claiming 6.0.8.

    -RepoName must include the namespace ("user/repo"): `docker push` cannot
    push a bare local name, so the old default failed after the build had been
    paid for. When RepoName differs from -Source (the name scripts/build.ps1
    tagged), the image is tagged for the registry first.

    -DryRun prints the tag/push steps and touches nothing.

.EXAMPLE
    docker login
    .\scripts\push.ps1 -Tag 6.2-2026-11-10 -RepoName staticxg7/paraview_anari_usd

.EXAMPLE
    .\scripts\push.ps1 -Tag 6.2-2026-11-10 -RepoName staticxg7/paraview_anari_usd -DryRun
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$Tag,
    [string]$RepoName = 'staticxg7/paraview_anari_usd',
    [string]$Source = 'paraview_anari_usd',
    [switch]$Latest,
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'

# Docker Hub needs "namespace/repository". Reject a bare name here rather than
# after `docker push` has already started: the error docker gives is
# "invalid reference format" or a misleading permission denied.
if ($RepoName -notmatch '/') {
    throw "RepoName '$RepoName' has no namespace - use -RepoName <dockerhub-user>/paraview_anari_usd"
}

$pairs = @(
    @{ Local = "${Source}:$Tag"; Remote = "${RepoName}:$Tag" },
    @{ Local = "${Source}:6.2"; Remote = "${RepoName}:6.2" }
)
if ($Latest) {
    $pairs += @{ Local = "${Source}:latest"; Remote = "${RepoName}:latest" }
}

# Fail before the first byte if a tag this push needs is missing locally.
foreach ($p in $pairs) {
    docker image inspect $p.Local *> $null
    if ($LASTEXITCODE -ne 0) {
        throw "no local image $($p.Local) - run scripts/build.ps1 first"
    }
}

foreach ($p in $pairs) {
    if ($p.Local -ne $p.Remote) {
        Write-Host "tag  $($p.Local) -> $($p.Remote)"
        if (-not $DryRun) {
            docker tag $p.Local $p.Remote
            if ($LASTEXITCODE -ne 0) { throw "docker tag $($p.Remote) failed" }
        }
    }
    Write-Host "push $($p.Remote)"
    if (-not $DryRun) {
        docker push $p.Remote
        if ($LASTEXITCODE -ne 0) { throw "docker push $($p.Remote) failed" }
    }
}

if ($DryRun) {
    Write-Host ''
    Write-Host 'dry run - nothing tagged or pushed'
    return
}

Write-Host ''
Write-Host 'digest (pin this in compose files):'
docker image inspect "${RepoName}:$Tag" --format '{{index .RepoDigests 0}}'
