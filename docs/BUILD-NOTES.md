# What was done, and why

Build date: **2026-11-10**; last updated: **2026-12-14**. Target image:
`paraview_anari_usd:6.2-2026-12-14-r5`.

This file records how the image is built and what each decision is for. If you
are reading this because something broke, start with
[§6 Verification](#6-verification).

---

## 1. The one-line summary

The image builds from `ubuntu:24.04` and inherits nothing:

```text
6.0.9 (previous)                    this image
----------------                    ----------
inherited: desktop, device,         built here: everything
ANARI SDK, OpenUSD, examples,       /opt/pv62 (ParaView 6.2.0)
presets; replaced only ParaView     /opt/usd  (OpenUSD 25.11)
                                    /usr/local (ANARI SDK, device, examples)
```

There is no `/opt/pv61` and no trace of the old base in the layer history. The
recipe is `docker/Dockerfile.scratch`; `docker/Dockerfile` (the inheritance
recipe) is kept for reference and needs `-Inherit -Base`.

## 2. The nine stages

| # | stage | from | what it does |
|---|---|---|---|
| 1 | `sys` | `ubuntu:24.04` | runtime packages: tigervnc + noVNC + fluxbox/tint2/picom, Qt6 runtime, X/GL, libzmq, python3 |
| 2 | `sys-build` | `sys` | build-essential, cmake/ninja, Qt6 dev, X/GL dev, cppzmq, OpenMPI |
| 3 | `usd-build` | `sys-build` | OpenUSD 25.11 → `/opt/usd` (core libs only: no imaging, no usdview, no Python) |
| 4 | `anari-build` | `sys-build` | ANARI SDK 0.16.0 → `/usr/local` (debug/helide/sink devices; `BUILD_TESTING=ON` only to get `anariRenderTests`) |
| 5 | `device-build` | `anari-build` + `COPY --from=usd-build /opt/usd` | the ANARI-USD device and `libUsdBridge_Volume.so` → `/usr/local/lib` |
| 6 | `examples-build` | `anari-build` | the nine examples from `vendor/` → `/usr/local/bin` |
| 7 | `presets` | `sys` | `make_presets.py` generates four presets; `vendor/presets/pathlines` is copied |
| 8 | `pv-build` | `anari-build` | ParaView `v6.2.0` against patched VTK → `/opt/pv62`, then `libpvtime.so` |
| 9 | runtime | `sys` | copies the artifacts out of 3–8, installs launchers/theme, sets `ENV` |

`device-build` is based on `anari-build` (not on `usd-build`) so the device is
compiled against exactly the ANARI headers and libraries the final image ships,
with `/opt/usd` copied in for the USD side.

## 3. Pins, and why they are asserted

Every pin is a `--build-arg` **and** a hard assertion inside the stage: the
clone is followed by `git rev-parse HEAD` and the build fails if the tag has
moved. A retagged upstream cannot land silently.

| component | tag | commit |
|---|---|---|
| OpenUSD | `v25.11` | `363a7c8d8d1937072a5f0989e91faf72eb1fa76` |
| ANARI-SDK | `v0.16.0` | `7534bd263d6ff97764eda93d0e1bd6bd2f108c32` |
| ANARI-USD | `feat/zmq-password-auth` | `853665145024246c136214be9a57aaf0a98518eb` |
| ParaView | `v6.2.0` | `fbc86500` |
| VTK (submodule) | — | `a970ec452229b1a0953684c00ecd9fe612778b8a` |

`scripts/build.ps1` exposes `-UsdCommit`, `-AnariCommit` and `-AnariUsdCommit`
for a deliberate bump; the ParaView/VTK pins live in the Dockerfile.

## 4. Why the VTK patch is a backport

ParaView `v6.2.0` pins VTK `a970ec452229b1a0953684c00ecd9fe612778b8a`
(9.7.1, 2026-09-25).

The fix, [VTK MR !13830 "ANARI: fix update for timestep"](https://gitlab.kitware.com/vtk/vtk/-/merge_requests/13830),
merged 2026-10-22 as `2a49f52e`. A merge-base check confirmed `a970ec45` is an
ancestor of the merge commit, i.e. **9.7.1 does not contain it**.

Between 9.7.1 and the merge, VTK refactored `Rendering/ANARI` into
`Rendering/ANARI/Core` + `Rendering/ANARI/OpenGL` and renamed the module
`VTK::RenderingAnari` → `VTK::RenderingAnariCore`. ParaView 6.2.0 still refers
to the old module, so the merge commit cannot be applied as-is. The four
*semantic* edits were ported onto the 9.7.1 layout.

### `patches/0001-anari-timestep-update.patch`

| # | file | change |
|---|---|---|
| 1 | `vtkAnariPolyDataMapperNode.cxx` | `ActorWasModified()`: compare `RenderTime` with `GetRedrawMTime()`, not `GetMTime()` |
| 2 | same | `Synchronize()`: split `if (!prepass \|\| !ActorWasModified())` into two early returns and drop `RenderTime = GetMTime()` |
| 3 | same | after the poly lookup, stamp `RenderTime = GetRedrawMTime()`, remember `PolyDataMTime`, return when the geometry is unchanged |
| 4 | same | after `AnariRenderPoly(...)`: `MapperMTime = mapper->GetMTime()` |
| 5 | `vtkAnariPolyDataMapperNode.h` | add `vtkMTimeType PolyDataMTime = 0; MapperMTime = 0;` |
| 6 | `vtkAnariCompositePolyDataMapperNode.cxx` | `RenderTime = GetRedrawMTime()` instead of `GetMTime()` |

Why it matters: when ParaView changes the time step, the *actor* is modified
but the poly data object can be the same buffer at a new time. Gating on
`GetMTime()` left the ANARI node believing nothing had changed, so the device
was never triggered and the view stayed on the first frame.

The patch was generated against the real blobs (the `index 8e7a4f5..` line
matches the tree id GitLab reports for `Rendering/ANARI/CMakeLists.txt` at
`a970ec45`), not hand-typed, and is applied with `git -C VTK apply --verbose`.

### `patches/0002-anari-sdk-version-gate.patch`

VTK 9.7.1 has:

```cmake
vtk_module_find_package(PACKAGE anari VERSION 0.12.1 FORWARD_VERSION_REQ MINOR CONFIG_MODE)
```

`FORWARD_VERSION_REQ MINOR` means `>=0.12.1 <0.13`, and this image ships
**ANARI 0.16.0**. Configure would stop with "Could not find a configuration
file for package anari that is compatible with requested version 0.12.1". The
patch raises the floor to `0.16.0`, which is what is actually built and what the
device links against. The SONAME (`libanari.so.0`) is stable, so runtime
compatibility is unchanged.

### `patches/0003-anari-016-light-extensions.patch`

Raising the version gate is enough for configure, not for compilation. ANARI
0.16's `ANARIExtensions` struct in `anari/frontend/anari_extension_utility.h`
no longer has an `ANARI_KHR_AREA_LIGHTS` member at all — the area-light flags
were split into `ANARI_KHR_LIGHT_QUAD`, `ANARI_KHR_LIGHT_PRIMARY_VISIBILITY`
and per-light-type extensions. VTK 9.7.1 names the removed member **three
times** in `vtkAnariLightNode.cxx`, a hard compile error:

| # | file | change |
|---|---|---|
| 1 | `vtkAnariLightNode.cxx` | SFINAE helper `AnariSupportsLightVisibility()` probes `ANARI_KHR_LIGHT_PRIMARY_VISIBILITY`, falls back to `ANARI_KHR_AREA_LIGHTS` only if the headers still have it |
| 2 | same | `radius` and `angularDiameter` set unconditionally — in 0.16 they belong to `KHR_LIGHT_POINT` / `KHR_LIGHT_DIRECTIONAL` |
| 3 | same | the `visible` light parameter is guarded by the helper; the warning names the current extension |
| 4 | `Testing/Cxx/TestAnariShadows.cxx` | comment and check → `ANARI_KHR_LIGHT_QUAD` (test only; `VTK_BUILD_TESTING=OFF`) |

Verified by compiling the three `vtkRenderingAnari` objects inside `pv-build`
against the real 0.16 headers; all three are clean.

## 5. The runtime contract

### Environment

The `ENV` block in the runtime stage is the contract:

```text
PVDIR=/opt/pv62
LD_LIBRARY_PATH=/opt/usd/lib:/usr/local/lib
ANARI_LIBRARY=usd            ANARI_LIBRARY_PATH=/usr/local/lib
ANARI_MODULE_PATH=/usr/local/lib/anari:/usr/local/lib
ANARI_USD_DISABLE_GC=1       (the device aborts without this)
DISPLAY=:1                   LIBGL_ALWAYS_SOFTWARE=1
JUSYNC_AUTOSTART_PV=0        JUSYNC_PRESET=fast-morph
```

`/opt/pv62/anari-env.sh` is the single source of truth for the rest and is
sourced by the desktop session, the launcher, the preset switcher and
`/etc/profile.d`. It rebuilds `LD_LIBRARY_PATH` in a fixed order:

```text
ANARI_LIBRARY_DIR : USD_LIB_DIR : PVDIR/lib : /usr/local/lib : inherited
```

`USD_LIB_DIR` is listed **explicitly**, not taken from the inherited value. That
is not belt-and-braces: Tigervnc's session manager starts `~/.xsession` with a
scrubbed environment (no `LD_LIBRARY_PATH` at all), so on the desktop path the
image `ENV` is gone by the time ParaView starts. Without the explicit entry the
device fails to `dlopen` its USD dependencies and the broker on 5556 never
binds:

```text
failed to load ANARILibrary 'usd'
  ... libusd_usdGeom.so: cannot open shared object file
```

That was observed on this build, fixed in `docker/scratch/anari-env.sh`, and is
now covered by `scripts/verify.sh` (§6, check 8).

### Autostart is off by default

`JUSYNC_AUTOSTART_PV=0` means the desktop comes up bare: fluxbox, tint2 and an
xterm. Nothing is launched for you, and a crashing renderer stays visible
instead of being respawned in a loop. Set the variable to `1` to get the old
behaviour (`JUSYNC_PRESET` opens on start). Both compose files and
`.env.example` default it to `0`, so compose does not override the image with
the *old* default.

### Ports

`NOVNC_PORT` and `VNC_PORT` are honoured inside the container; `NOVNC_PORT`,
`DATA_PORT` and `BIND_ADDR` compose the host mapping. The 5556 *container*
port is deliberately fixed: the device creates its ZMQ broker on a hard-coded
5556 and reads no port variable, so only the host side is a knob.

`DATA_PORT` moves the host side only (`-p 5557:5556`). A TCP connect to the
published port proves nothing — Docker's proxy accepts and then resets when
nothing is behind it. Speak ZMTP (64-byte greeting) to tell the difference.

### Presets

`vendor/presets/make_presets.py` writes the `.pvsm` state files. Each
`RenderView` proxy **must** carry:

```xml
<Property name="EnableANARI"><Element index="0" value="1"/></Property>
<Property name="ANARILibrary"><Element index="0" value="usd"/></Property>
<Property name="EnableOSPRay"><Element index="0" value="0"/></Property>
```

Without them ParaView restores the view on its OpenGL backend, the `usd` device
is never loaded and nothing listens on 5556 — a silently empty stream. The
generator did miss them; `fast-morph.pvsm` was 6,726 B with zero ANARI lines
against 7,416 B with four. Fixed in the generator and asserted for every preset
by `scripts/verify.sh`.

`pathlines` data is vendored (`vendor/presets/pathlines/`, ~800 KB); its
generator was not kept. The other four are generated at build time.

## 6. Verification

`scripts/verify.ps1` runs every automated check in `scripts/verify.sh` inside
the container. The commands are spelled out here so they can be run
individually; each has an expected result.

```bash
# 1. version (the image sets DISPLAY=:1, so use the offscreen platform)
docker run --rm -e DISPLAY= -e QT_QPA_PLATFORM=offscreen \
  --entrypoint sh paraview_anari_usd:6.2 -c 'paraview --version'
#    -> "paraview version 6.2.0"

# 2. the ANARI module is the patched 6.2 build
docker run --rm --entrypoint sh paraview_anari_usd:6.2 -c \
  'grep -ac KHR_LIGHT_PRIMARY_VISIBILITY /opt/pv62/lib/libvtkRenderingAnari-pv6.2.so'
#    -> 1  (grep the extension name, not "…::visible": the linker merges string
#            suffixes, so the full literal is not contiguous)
#    MR !13830 has no symbol to grep - GetMTime() -> GetRedrawMTime() is
#    virtual. It is enforced at build time: the Dockerfile refuses to build
#    unless `git apply` of patches/ succeeds.

# 3. pvtime still resolves its symbols on 6.2
docker run --rm --entrypoint sh paraview_anari_usd:6.2 -c \
  'grep -ac _ZN9vtkPVView11SetViewTimeEd /opt/pv62/lib/libvtkRemotingViews*.so*'
#    -> 1  (empty means pvtime is a no-op and the temporal fix looks broken)

# 4. self-contained: no 6.1 tree, no base image strings
docker run --rm --entrypoint sh paraview_anari_usd:6.2 -c \
  'test ! -d /opt/pv61 && echo no-pv61; grep -rl /opt/pv61 /usr/local/bin /etc/profile.d /root/Desktop || true'
docker history paraview_anari_usd:6.2 --no-trunc --format '{{.CreatedBy}}'   # (host)
#    -> no "6.0.9", "pv-anari-usd" or "/opt/pv61" in any command

# 5. the desktop path really can load the device (the scrubbed-env bug)
docker run --rm --entrypoint sh paraview_anari_usd:6.2 -c \
  'env -i PATH=/usr/bin:/bin sh -c ". /opt/pv62/anari-env.sh; case :\$LD_LIBRARY_PATH: in *:/opt/usd/lib:*) echo ok;; *) echo MISSING;; esac"'
#    -> ok

# 6. autostart default is off
docker run --rm --entrypoint sh paraview_anari_usd:6.2 -c 'echo $JUSYNC_AUTOSTART_PV'
#    -> 0

# 7. the broker binds when a preset runs
docker run -d --name pv -p 127.0.0.1:6080:6080 -p 127.0.0.1:5556:5556 \
  -e JUSYNC_AUTOSTART_PV=1 paraview_anari_usd:6.2
#    inside: /proc/net/tcp shows 5556 in LISTEN, /tmp/paraview-session.log has
#    no "ANARI::ERROR"; from the host a ZMTP greeting gets a 64-byte reply

# 8. the temporal behaviour itself (the reason for all of this)
#    desktop -> "ParaView preset: fast-morph" (80 frames, dt=0.02)
#    step 1 -> 2 -> 3: the geometry must change on each step
#    also try: jusync-preset mesh (40 frames) or pathlines (100 frames)
```

If (8) fails but (1)–(7) pass, the problem is the device, not the mapper —
check `/tmp/paraview-session.log` for `[JusyncAnim]` and `ANARI::ERROR` lines.

## 7. Memory, and why `JOBS=8`

The recipe builds with `-j 8`. `-j 16` is **not** safe here: BuildKit died with

```text
rpc error: code = Unavailable desc = ... EOF
```

at `[217/15033]` in the ParaView stage, inside a 16 GB Docker VM on a 32-thread
host. The VM was OOM-killed, not the compiler. Every stage declares
`ARG JOBS`, so changing it also discards the whole cache — budget for a full
rebuild when you experiment.

## 8. Known gaps

- `.pvsm` presets use `ServerManagerState version="6.1.0"`. They load in 6.2
  with ANARI active (verified: *Enable Rendering with ANARI* ticked, backend
  `usd:default`), so re-saving them is cosmetic
  ([`BUMPING-PARAVIEW.md`](BUMPING-PARAVIEW.md#5-re-save-the-presets)).
- `opalx-fodo` is not reproduced; its generator is not available. The five
  shipped presets exercise the same time-series path.
- The `pathlines` preset data is vendored rather than generated.
