# paraview_anari_usd

A **self-contained** ParaView 6.2 image: `ubuntu:24.04` plus everything built
from source inside it — OpenUSD, the ANARI SDK, the ANARI-USD device, nine ANARI
examples, five streaming presets and ParaView 6.2 — with a VNC/noVNC desktop and
the VTK fix that makes the ANARI backend follow ParaView's time step.

Nothing is inherited from another image. The recipe is
[`docker/Dockerfile.scratch`](Dockerfile.scratch) and it builds from
`ubuntu:24.04` alone. Run the commands in this file from the repository root.

| | |
|---|---|
| image | `staticxg7/paraview_anari_usd:6.2-2026-12-14-r5` |
| base | `ubuntu:24.04` (nothing inherited) |
| ParaView | 6.2.0 (`v6.2.0`, commit `fbc86500`) |
| VTK | 9.7.1 (`a970ec45`) + [MR !13830](https://gitlab.kitware.com/vtk/vtk/-/merge_requests/13830) backport; two API patches for ANARI 0.16 |
| OpenUSD | 25.11 (`v25.11`, `363a7c8d`) |
| ANARI SDK | 0.16.0 (`v0.16.0`, `7534bd26`) |
| device | [ANARI-USD](https://github.com/staticx-g7/ANARI-USD) `feat/zmq-password-auth` (`8536651`) |
| desktop | VNC on `:1`, noVNC on <http://localhost:6080/vnc.html> |
| broker | JUSYNC ZMQ on `5556` (Unreal connects here) |
| size | 3.04 GB |

## Quick start

Published image — nothing to build:

```powershell
docker compose -f docker-compose.pull.yml up -d
start http://localhost:6080/vnc.html
```

If you built it locally (see Build), `docker compose up -d` runs
`paraview_anari_usd:6.2`.
Without compose at all:

```powershell
docker run -d --name pv-desktop -p 127.0.0.1:6080:6080 -p 127.0.0.1:5556:5556 staticxg7/paraview_anari_usd:6.2
start http://localhost:6080/vnc.html
```

The container starts to a **bare desktop**: window manager, taskbar and an
xterm, with no renderer running. Open a preset from the desktop, or:

```bash
docker exec -it pv-desktop jusync-preset          # list the shipped presets
docker exec -it pv-desktop jusync-preset fast-morph
```

To get the old behaviour — open `fast-morph` as soon as the container starts —
set `JUSYNC_AUTOSTART_PV=1` (see `.env.example`).

## Changing the ports

Nothing is hard-coded. Both compose files honour the same `.env`:

```powershell
cp .env.example .env
# NOVNC_PORT=8080   noVNC web UI, both sides of the mapping
# DATA_PORT=5557    host side of the ZMQ/USD stream (container stays 5556)
# VNC_PORT=5901     VNC inside the container (not published; noVNC proxies it)
# BIND_ADDR=127.0.0.1
docker compose up -d --force-recreate
# published image instead of a local build:
docker compose -f docker-compose.pull.yml up -d --force-recreate
start http://localhost:8080/vnc.html
```

Without compose, the container honours the same variables:

```powershell
docker run -d --name pv -e NOVNC_PORT=8080 -e VNC_PORT=5902 `
  -p 127.0.0.1:8080:8080 -p 127.0.0.1:5557:5556 staticxg7/paraview_anari_usd:6.2
```

`DATA_PORT` moves only the **host** side: the ANARI-USD device creates its ZMQ
broker on a hard-coded 5556 inside the container, so `-p 5557:5556` is correct
and `-p 5557:5557` would publish nothing. A TCP connect to the published port
is not proof either — Docker's proxy accepts it whether or not anything is
listening. Speak ZMTP to it (a 64-byte greeting) if you want to know.

## Build

```powershell
.\scripts\build.ps1                  # -> paraview_anari_usd:6.2-2026-12-14-r5
.\scripts\build.ps1 -Jobs 8 -NoCache
.\scripts\build.ps1 -DryRun          # print the docker command, build nothing
.\scripts\push.ps1 -Tag 6.2-2026-12-14-r5
```

Pushes to Docker Hub are manual. The GitHub Actions workflow only builds and
runs the C++ test suite; it does not build or publish the container image.

A cold build is several hours; the ParaView stage dominates. `-Jobs 8` is the
default and is also the **ceiling**: `-Jobs 16` OOM-kills BuildKit in a 16 GB
Docker VM (`rpc error: code = Unavailable ... EOF`). Every stage declares
`ARG JOBS`, so changing it invalidates the whole cache.

Raw docker, if you prefer:

```powershell
docker build -f docker/Dockerfile.scratch `
  --build-arg IMAGE_TAG=6.2-2026-12-14-r5 `
  --build-arg IMAGE_CREATED=2026-12-14T00:00:00Z `
  -t paraview_anari_usd:6.2-2026-12-14-r5 .
```

The old inheritance recipe (`docker/Dockerfile`, base 6.0.9) is kept for
reference only and needs `-Inherit -Base <image:tag>`.

## What is in it

```text
/opt/pv62                      ParaView 6.2.0 (built here)
/opt/pv62/lib/libpvtime.so     time bridge (LD_PRELOAD)
/opt/usd                       OpenUSD 25.11 (built here, 43 shared libs)
/usr/local/lib/libanari_library_usd.so    the ANARI-USD device
/usr/local/lib/libanari.so.0   ANARI SDK 0.16.0
/usr/local/bin/anari*          9 example binaries + anariRenderTests
/opt/jusync/presets            streamlines, large-cloud, fast-morph, mesh,
                               pathlines (opalx-fodo is dropped - see Known gaps)
```

There is no `/opt/pv61`.

## Tags

Published at <https://hub.docker.com/r/staticxg7/paraview_anari_usd>.
Current published build: `6.2-2026-12-14-r5` (`6.2` points at the same image).

| tag | meaning |
|---|---|
| `6.2-YYYY-MM-DD` | immutable build |
| `6.2-YYYY-MM-DD-rN` | 2nd, 3rd build that day |
| `6.2` | moving alias |
| `latest` | opt-in only (`-Latest`) |

## Docs

| file | for |
|---|---|
| [`docs/BUILD-NOTES.md`](../docs/BUILD-NOTES.md) | the nine stages, the pins, the VTK patches, and how to verify it |
| [`docs/BUMPING-PARAVIEW.md`](../docs/BUMPING-PARAVIEW.md) | move to ParaView 6.3 / 6.4 |
| [`docs/EXTENDING.md`](../docs/EXTENDING.md) | change a pin, turn on Python, rebuild one component |
| [`docs/JUSYNC-SETUP.md`](../docs/JUSYNC-SETUP.md) | run the container and connect a JUSYNC client |
| [`QUICKSTART.md`](../QUICKSTART.md) | five-minute pull, run and connect walkthrough |
| [`README.md`](../README.md) | the JUSYNC middleware and Unreal plugin |

## Check it works

```powershell
.\scripts\verify.ps1 -Image paraview_anari_usd:6.2
```

Runs, inside the container: version, ANARI module present and linked against
`libanari.so.0`, the ANARI 0.16 light port compiled in (the timestep patch is
enforced at build time — its effect is virtual and has no symbol to grep),
`libpvtime` hooks resolvable, no `/opt/pv61`, five presets that actually enable
ANARI, nine examples, the device, the USD library path the desktop needs, the
autostart default, and the ports knob. Or by hand:

```bash
docker run --rm --entrypoint sh paraview_anari_usd:6.2 -c 'paraview --version'
# paraview version 6.2.0
```

Then the important one, which no script can judge: open `fast-morph` in the
desktop and step 1 → 2 → 3. The geometry must change on every step. Before
the VTK patch it did not.

## Known gaps

- `opalx-fodo` (a 31 MB, 201-frame demo series inherited from 6.0.9) is not
  reproduced. The other five presets are `.pvd` time series and demonstrate the
  same thing.
- The five shipped `.pvsm` presets use `ServerManagerState version="6.1.0"`.
  They load in 6.2 with ANARI active (verified: the *Enable Rendering with
  ANARI* box is ticked and the backend reports `usd:default`), so re-saving them
  is cosmetic (`docs/BUMPING-PARAVIEW.md` §5).
- `pathlines` preset data is vendored (`vendor/presets/pathlines/`, ~800 KB,
  100 `.vtp` files): its generator was not kept with the others. The other four
  are generated at build time by `vendor/presets/make_presets.py`.
