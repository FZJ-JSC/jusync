# Changing things (overlays and pins)

The default build is `docker/Dockerfile.scratch`: it compiles OpenUSD, the
ANARI SDK, the device, the examples, the presets and ParaView from source. There
is no base image to inherit and no `/opt/pv61`. The recipes below are the
supported ways to change it without breaking that.

---

## 1. Move a pin (OpenUSD / ANARI SDK / device)

Each stage asserts the commit it clones, so a bump is two edits: the `--build-arg`
and the expected commit.

```powershell
.\scripts\build.ps1 -UsdCommit  <sha> `
                    -AnariCommit <sha> `
                    -AnariUsdCommit <sha>
```

`scripts/build.ps1` passes them through, but the Dockerfile's `ARG …_COMMIT`
defaults are what the assertion compares against. When the new build fails with

```text
ERROR: OpenUSD v25.11 is <new sha>, expected <old sha>
```

that is the assertion doing its job — update the `ARG` default in the same
change and commit them together, or the next cold build fails again.

The device is cloned at branch `feat/zmq-password-auth` and pinned by commit.
Keep both: the branch documents where it came from, the commit makes the build
reproducible.

## 2. Turn on ParaView Python

```powershell
.\scripts\build.ps1 -UsePython -Tag 6.2-python
```

Gives you `pvpython` / `pvbatch` in `/opt/pv62/bin`, which is what you want for:

- scripted preset re-saving instead of clicking through the GUI,
- automated temporal regression (`SaveScreenshot` at t=1e-6 vs t=2e-6, diff),
- anything `docs/BUMPING-PARAVIEW.md` §5 asks for.

Cost: it lengthens the ParaView stage and the image. Keep the Python build as a
separate tag; don't publish it over `:6.2`.

## 3. Rebuild one stage

Only the stage you target and the ones after it run; the rest come from cache.

```powershell
# just the presets (seconds) - e.g. after editing make_presets.py
docker build -f docker/Dockerfile.scratch --target presets -t pvscratch:presets .

# the ParaView tree only
docker build -f docker/Dockerfile.scratch --target pv-build --build-arg JOBS=8 -t pvscratch:pv .

# device only (needs anari-build and usd-build, usually cached)
docker build -f docker/Dockerfile.scratch --target device-build -t pvscratch:device .
```

Cache caveat: every stage declares `ARG JOBS`, so changing `-Jobs` invalidates
all of them. `JOBS=8` is the safe ceiling in a 16 GB Docker VM; `-j 16`
OOM-kills BuildKit (see `docs/BUILD-NOTES.md` §7).

## 4. Change or add a preset

`vendor/presets/make_presets.py` generates `streamlines`, `large-cloud`,
`fast-morph` and `mesh`; `vendor/presets/pathlines/` is vendored data because
its generator was not kept.

The generator writes `.pvsm` state files, not datasets, and the state — not the
data — is what selects the renderer. Every `RenderView` proxy must carry:

```xml
<Property name="EnableANARI"><Element index="0" value="1"/></Property>
<Property name="ANARILibrary"><Element index="0" value="usd"/></Property>
<Property name="EnableOSPRay"><Element index="0" value="0"/></Property>
```

Without them the view restores on OpenGL, the `usd` device is never loaded and
the ZMQ broker never binds 5556. `scripts/verify.sh` fails the build's
verification if a preset is missing them, so add a new preset to that loop too.

To add a generated preset: write a `build_<name>()` following the existing
ones, register it in `main`, then rebuild `--target presets`. For a vendored
one: drop `<name>/` with `<name>.pvsm`, `<name>.pvd` and `preset.meta` into
`vendor/presets/` and add a `COPY` plus the list entry in the Dockerfile.

## 5. Rebuild the device's own examples (legacy overlay)

`docker/Dockerfile.device` builds the device's `examples/` tree on top of an
already-built tag. It is **obsolete for the published image** — the scratch
recipe already builds the nine examples from `vendor/` — and only exists if you
want that upstream tree instead.

Two facts if you use it:

- `examples/` was removed from ANARI-USD in commit `10fa108` ("move container rig
  and examples to the anari-usd-rig repo"). It exists at **`43ea492` and
  earlier**, and contains the targets the image ships.
- `docker/Dockerfile.device` expects a checked-out `anari-usd/` at the repo
  root.

```powershell
git submodule add https://github.com/staticx-g7/ANARI-USD.git anari-usd
git -C anari-usd checkout 43ea492
docker build -f docker/Dockerfile.device -t paraview_anari_usd:6.2-device .
```

Verify:

```bash
docker run --rm --entrypoint sh paraview_anari_usd:6.2-device -c \
  'ls -l /usr/local/lib/libanari_library_usd.so; ls /usr/local/bin/anari*'
```

Then re-run the temporal check from `BUILD-NOTES.md` §6 — a rebuilt device is a
different device, and the time-stamp path goes through it.

> Do **not** build `USD_DEVICE_MPI_ENABLED=ON` into this image by accident: the
> runtime has no `mpirun` wiring and the JUSYNC broker expects one rank. It will
> configure fine and fail at run time.

## 6. The legacy inheritance recipe

`docker/Dockerfile` lays the 6.2 ParaView tree over `staticxg7/pv-anari-usd:6.0.9`.
It still builds, but it is not what the project ships and it cannot be
reproduced from source now that the scratch recipe exists:

```powershell
.\scripts\build.ps1 -Inherit -Base staticxg7/pv-anari-usd:6.0.9 -Tag 6.2-legacy
```

Use it only to A/B a 6.2 problem against the 6.0.9 world; `export-from-609.ps1`
archives the parts that exist only inside that image.
