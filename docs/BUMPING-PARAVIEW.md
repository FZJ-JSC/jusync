# Bumping ParaView

Runbook for moving this image from 6.2 to 6.3 / 6.4 / 6.5. Everything here is
deliberately mechanical: the Dockerfile asserts its assumptions, so a bump
either works or fails early with a message that names the next step.

Estimated effort: 2–4 h, mostly compile time. One build, one GUI pass.

---

## 0. TL;DR

```powershell
# 1. pick the tag, read the VTK it pins
$PV = 'v6.3.0'
git ls-remote --tags https://gitlab.kitware.com/paraview/paraview.git $PV

# 2. does that VTK still have the bug?
#    (see §2 - one API call, or a 5-line clone)

# 3. edit the two constants in docker/Dockerfile.scratch:
#      ARG PV_VERSION=v6.3.0
#      ARG VTK_COMMIT=<the pin you just measured>

# 4. build
.\scripts\build.ps1 -PVVersion v6.3.0 -Jobs 8

# 5. if the build stops, the error message tells you which of §3-§4 applies
```

---

## 1. Find the VTK pin of the new ParaView tag

The pin is the submodule commit stored in the ParaView tree:

```powershell
$PV='v6.3.0'
git clone --depth 1 --branch $PV --filter=blob:none https://gitlab.kitware.com/paraview/paraview.git pv-check
git -C pv-check ls-tree HEAD VTK
# 160000 commit <SHA>    VTK     <- this is VTK_COMMIT
```

Without a clone, the GitLab API gives the same thing:

```powershell
# project id 14 = paraview/paraview, 13 = vtk/vtk
$PV='v6.3.0'
$tree = Invoke-RestMethod "https://gitlab.kitware.com/api/v4/projects/14/repository/tree?ref=$PV&path=VTK&per_page=5"
$pin  = (Invoke-RestMethod "https://gitlab.kitware.com/api/v4/projects/14/repository/commits/$PV").id
# then read the submodule entry:
Invoke-RestMethod "https://gitlab.kitware.com/api/v4/projects/14/repository/blobs/$((Invoke-RestMethod "https://gitlab.kitware.com/api/v4/projects/14/repository/tree?ref=$PV&per_page=100" | Where-Object name -eq 'VTK').id)/raw"
```

Simplest reliable route is the clone; the API only pays off if you bump often.

## 2. Decide whether the patch is still needed

The fix is present when `ActorWasModified()` compares `RenderTime` against
`GetRedrawMTime()`:

```powershell
$pin='<sha from step 1>'
$hdr = "https://gitlab.kitware.com/api/v4/projects/13/repository/files/Rendering%2FANARI%2FvtkAnariPolyDataMapperNode.cxx/raw?ref=$pin"
(Invoke-WebRequest $hdr -UseBasicParsing).Content -split "`n" |
  Select-String -Context 1,3 'ActorWasModified\(\) const'
```

| what you see | meaning | action |
|---|---|---|
| file 404, `Rendering/ANARI/Core/` exists | VTK re-refactored the module again | see §3 |
| `GetRedrawMTime()` | fix is upstream | build with `-ApplyVtkPatchOff` (arg `APPLY_VTK_PATCH=0`) |
| `GetMTime()` | fix absent, layout unchanged | keep the patch; check it still applies (§4) |

Quick local check if you already cloned VTK:

```bash
grep -A3 'ActorWasModified() const' Rendering/ANARI*/vtkAnariPolyDataMapperNode.cxx
```

## 3. If the ANARI module moved or was renamed

`docker/Dockerfile.scratch` enables ANARI with a ParaView option (not a VTK module flag):

```dockerfile
-DPARAVIEW_ENABLE_ANARI=ON    # required: the module is EXCLUSIVE

If VTK renamed it (it became `RenderingAnariCore` on master after 6.2), the
configure step will report no such module. Find the new name and update both
the flag and the patch paths:

```powershell
$pin='<sha>'
Invoke-RestMethod "https://gitlab.kitware.com/api/v4/projects/13/repository/tree?ref=$pin&path=Rendering%2FANARI&per_page=100" |
  Select-Object name,type
# then read Rendering/ANARI/<dir>/vtk.module -> NAME / LIBRARY_NAME
```

ParaView itself may also need to know: check
`git -C paraview grep -n RenderingAnari` for its own references. If ParaView's
copy already uses the new name, only the flag changes. If not, either keep the
older VTK or add the rename to the patch set (a `vtk.module` rename is a
one-line diff plus the `LIBRARY_NAME`).

## 4. Refresh the patches when they stop applying

Symptom: `git apply` fails inside `pv-build` with "patch does not apply".

All three patches are candidates, not just 0001: a VTK bump can move the
`Synchronize()` body (0001), the `find_package(anari ...)` line (0002), or
`vtkAnariLightNode.cxx` (0003). Reproduce each separately; `git apply --check`
tells you which one moved.

```bash
# in a scratch clone of VTK at the new pin
git clone --depth 1 https://gitlab.kitware.com/vtk/vtk.git vtk
cd vtk && git fetch --depth 1 origin <PIN> && git checkout <PIN>

for p in /path/to/patches/*.patch; do git apply --check "$p" || echo "MOVE: $p"; done

git apply --3way /path/to/patches/0001-anari-timestep-update.patch
# resolve the conflict by hand, then regenerate from the result:
git diff > /path/to/patches/0001-anari-timestep-update.patch
```

Regenerate, never hand-edit offsets: the numbers in a `@@` header are the
first thing to rot, and a patch that applies with an offset silently targets
the wrong function.

After regenerating, check that every `ARG` in `docker/Dockerfile.scratch` still
matches the pins documented in `BUILD-NOTES.md`.

## 4b. Check configure before paying for a build

A full build is ~2 h; a configure-only probe is a few minutes, and it is the
only cheap way to see whether the patches apply and whether VTK's ANARI code
still compiles against the installed SDK:

```powershell
docker build -f docker/Dockerfile.scratch --target pv-build `
  --build-arg PROBE_CONFIGURE_ONLY=1 -t paraview_anari_usd:probe .

$c = docker run -d --entrypoint sh paraview_anari_usd:probe -c 'sleep infinity'
docker exec $c sh -c 'cd /build && ninja -t targets all | grep vtkAnari'
# compile just the ANARI sources that a patch touches:
docker exec $c sh -c 'cd /build && ninja \
  VTK/Rendering/ANARI/CMakeFiles/vtkRenderingAnari.dir/vtkAnariLightNode.cxx.o \
  VTK/Rendering/ANARI/CMakeFiles/vtkRenderingAnari.dir/vtkAnariPolyDataMapperNode.cxx.o \
  VTK/Rendering/ANARI/CMakeFiles/vtkRenderingAnari.dir/vtkAnariCompositePolyDataMapperNode.cxx.o'
docker rm -f $c
```

A probe image is not usable as an image (nothing is installed). It exists to
answer "do the patches apply and do they compile?" before the long build.

## 5. Re-save the presets

The five `.pvsm` files were saved by ParaView 6.1. 6.2/6.3 load them, but a
re-save removes the version warning and proves the state still resolves. On
this image that is cosmetic rather than required: a fresh session loads them
with *Enable Rendering with ANARI* ticked and the backend on `usd:default`
(`docs/BUILD-NOTES.md` §8).

With `PV_USE_PYTHON=OFF` (the default) this is a GUI step:

1. `docker compose up -d`, open <http://localhost:6080/vnc.html>.
2. `jusync-preset streamlines` (repeat for `large-cloud`, `fast-morph`, `mesh`,
   `pathlines`). `opalx-fodo` is not shipped.
3. In ParaView: **File → Save State**, overwrite
   `/opt/jusync/presets/<name>/<name>.pvsm`.
4. Copy the five files out:
   ```powershell
   docker cp pv-desktop:/opt/jusync/presets ./presets-live
   ```
5. If you want them baked into the image (rather than regenerated at build time),
   add a `COPY presets-live/ /opt/jusync/presets/` step to the runtime stage.

Faster alternative — build once with Python:

```powershell
.\scripts\build.ps1 -UsePython -Tag 6.3-python
```

then drive `pvbatch`/`pvpython` over each state and call `SaveState`.

## 6. Validate

Same automated checks as [`BUILD-NOTES.md` §6](BUILD-NOTES.md#6-verification), with
`/opt/pv62` replaced by the new tree (`/opt/pv63`, …) if you renamed it.

The two that actually decide whether the bump is good:

```bash
# symbol check - pvtime must still be able to hook ParaView
nm -D /opt/pv63/lib/libparaview.so* | grep SetViewTime

# behaviour check - step through fast-morph and watch the geometry move
```

If `nm` finds nothing, `libpvtime.so` is a no-op: the view will look "stuck"
exactly like the pre-patch bug, but the cause is the preload library, not VTK.
Fix `docker/pvtime.cpp` against the new symbol names before blaming the patch.

## 7. Tag and publish

```powershell
.\scripts\build.ps1 -PVVersion v6.3.0        # -> 6.3-2026-12-01
.\scripts\push.ps1  -Tag 6.3-2026-12-01
```

The date tag is immutable; `:6.2` keeps pointing at the last 6.2 build, and
`push.ps1` does not move `:latest` unless you pass `-Latest`. If you keep
publishing the new minor under a moving tag, decide explicitly whether it is
`6.3` only or also `latest`.

## 8. Things that will bite, in order of likelihood

1. **Patch does not apply** — the VTK code moved; §4.
2. **Module not found** — ANARI refactor; §3.
3. **ANARI API compile error** — 0.16 headers vs newer/older VTK expectations;
   patch the call sites, or build the ANARI module from the VTK commit where
   it matched.
4. **Qt too old** — ParaView may require a newer Qt than Ubuntu 24.04's 6.4.2.
   Symptom: `find_package(Qt6 x.y ...)` failure at configure. Then either pin
   the ParaView minor that matches noble, or add a newer Qt (aqtinstall / PPA)
   to `pv-build` **and** ship its runtime libs in the runtime stage.
5. **OOM** — `-Jobs` too high for the Docker VM's RAM; use 8.
6. **Disk** — a ParaView build tree is ~8–12 GB; prune with
   `docker system df` / `docker builder prune` between attempts.
