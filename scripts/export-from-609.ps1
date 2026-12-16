<#
.SYNOPSIS
    Archive the parts of pv-anari-usd:6.0.9 that only exist inside the image.

.DESCRIPTION
    The 6.2 image inherits these from the base image, so nothing here is needed
    to build it. This script exists so the base can be rebuilt or replaced
    later: the six presets (including the 31 MB opalx-fodo series, with its 201
    VTP frames), the launcher scripts and the device/ANARI/OpenUSD install
    trees are not in any public repository.

    Output is git-ignored.

.EXAMPLE
    .\scripts\export-from-609.ps1
#>
[CmdletBinding()]
param(
    [string]$Base = 'staticxg7/pv-anari-usd:6.0.9',
    [string]$OutDir = 'reference/6.0.9'
)

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
Push-Location $repoRoot
try {
    $dest = Join-Path $repoRoot $OutDir
    New-Item -ItemType Directory -Force -Path $dest | Out-Null

    Write-Host "creating container from $Base"
    $cid = (docker create $Base).Trim()
    if (-not $cid) { throw "docker create $Base failed" }

    try {
        $items = @(
            '/opt/jusync/presets'      # all six presets + opalx 201-frame series
            '/usr/local/bin/anari-env.sh'
            '/usr/local/bin/jusync-preset'
            '/usr/local/bin/jusync-anim-dt'
            '/usr/local/bin/jusync-frame-index'
            '/usr/local/bin/jusync-xstartup'
            '/usr/local/bin/paraview'
            '/usr/local/bin/pvserver'
            '/usr/local/bin/entrypoint.sh'
            '/etc/profile.d/jusync-anari.sh'
        )
        foreach ($p in $items) {
            Write-Host "  $p"
            docker cp "${cid}:$p" $dest 2>$null
        }

        # Provenance, so this archive is self-describing.
        docker image inspect $Base --format '{{json .}}' | Out-File -Encoding utf8 (Join-Path $dest 'image-inspect.json')
        @(
            "# $Base export"
            ''
            "exported : $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')"
            "digest   : $(docker image inspect $Base --format '{{.Id}}')"
            "size     : $(docker image inspect $Base --format '{{.Size}}') bytes"
            ''
            'Not exported (large, and reproducible from public sources):'
            '  /opt/usd              OpenUSD 25.11 runtime'
            '  /usr/local/lib        ANARI SDK 0.16.0 + device'
            '  /opt/pv61             ParaView 6.1 tree (superseded by /opt/pv62)'
        ) | Out-File -Encoding utf8 (Join-Path $dest 'README.md')
    }
    finally {
        docker rm $cid *> $null
    }

    Write-Host ''
    Write-Host "exported to $dest"
}
finally {
    Pop-Location
}
