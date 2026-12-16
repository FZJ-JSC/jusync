# JUSYNC: ParaView container and Unreal sample project

Two halves of the same pipeline. The container renders with the ANARI-USD device and
publishes a ZeroMQ broker on port 5556. The Unreal project connects to that broker
and streams geometry into the scene.

## Where the pieces live

| | |
|---|---|
| Unreal sample project | not public yet, see part 2 |
| JUSYNC middleware | <https://github.com/FZJ-JSC/jusync> |
| Container image | `staticxg7/paraview_anari_usd` on Docker Hub |
| Container build recipes | [`docker/`](../docker/) in this repository, see [`docker/README.md`](../docker/README.md) |

## 1. ParaView 6.2 with ANARI-USD

ParaView 6.2.0 on the ANARI-USD device, with a VNC desktop. Nothing to install on
the host beyond Docker.

### Pull and run

```powershell
docker pull staticxg7/paraview_anari_usd:6.2

docker run -d --name pv-desktop `
  --shm-size=1g `
  -p 127.0.0.1:6080:6080 `
  -p 127.0.0.1:5556:5556 `
  -v "${PWD}:/work" `
  staticxg7/paraview_anari_usd:6.2
```

Or, from this repository root, `docker compose -f docker-compose.pull.yml up -d`.

| port | what for |
|---|---|
| 6080 | noVNC web desktop |
| 5556 | ZMQ broker the ANARI-USD device opens when it renders; this is where Unreal connects |

Keep both on `127.0.0.1`. 5556 only listens while a renderer is running with ANARI
enabled. Check from the host:

```powershell
docker exec pv-desktop netstat -ltnp | Select-String 5556
```

### Open the desktop

<http://localhost:6080/vnc.html>, then Connect. If it asks for a password, the
image's configured value is `JUSYNC_VNC_PASSWORD` (default `jusync`); on Ubuntu
24.04 tigervnc has no `vncpasswd`, so it falls back to `-SecurityTypes none`.
The loopback binding is the access boundary either way, so do not publish the
port on a public address.

### Start ParaView

The desktop starts bare with no renderer running. Double-click one of the
preset icons, for example **ParaView preset: fast-morph**. The fluxbox menu
still has **Start ParaView** for an empty session, which runs
`/root/Desktop/start-paraview.sh` and execs
`/opt/pv62/start-paraview-anari.sh`. Same thing from a shell:

```powershell
docker exec -it pv-desktop start-paraview
```

The renderer does not autostart by default. To open a preset on container start,
add `-e JUSYNC_AUTOSTART_PV=1` to the `docker run` above.

### Example datasets

Five ready-to-open time series live in `/opt/jusync/presets`, already wired to the
ANARI device:

| preset | frames | data | size |
|---|---|---|---|
| `streamlines` | 40 | `field/*.vti` + `seeds.vtp` | 31 MB |
| `large-cloud` | 6 | `points/*.vtp`, 1M points | 161 MB |
| `fast-morph` | 80 | `points/*.vtp`, 30k points | 65 MB |
| `mesh` | 40 | `mesh/*.vtp` | 13 MB |
| `pathlines` | 100 | `points/*.vtp`, 256 particles | 836 KB |

```powershell
docker exec pv-desktop jusync-preset              # list
docker exec pv-desktop jusync-preset streamlines  # load one
```

Loading one restarts ParaView on the desktop with that state. A **JUSYNC Broker**
terminal pops up with the endpoint and the password for this run; if you close
it, read the password with:

```powershell
docker exec pv-desktop cat /tmp/anari-usd-broker.json
```

Or open the data by hand: **File > Open**, for example
`/opt/jusync/presets/streamlines/streamlines.pvd`, then **Apply**.

Also in the image:

- `/usr/local/bin/anari*` holds eight standalone ANARI demos that build a scene in
  code and render it through the device, no data files needed.
- There is no stock ParaView sample data; `/opt/pv62/share/doc/ParaView/examples` is
  empty.

### Turn on ANARI rendering

With a Render View selected, open its **Properties** panel and click the gear to show
all properties. Then set:

| property | value |
|---|---|
| `EnableANARI` | on |
| `ANARILibrary` | `usd` |

`visrtx`, `helide` and `environment` are listed in the dropdown but only `usd` is
installed. Enabling it loads `libanari_library_usd.so` and starts the broker on 5556.

The five presets already carry `EnableANARI=1` and `ANARILibrary=usd`. Opening a
dataset directly does not: the view stays on OpenGL until you set those two
properties.

To see whether geometry is actually being published:

```powershell
docker exec pv-desktop tail -f /tmp/paraview-session.log
```

`[JusyncAnim] sample+ 'vtk_actor_N' t=... pts=...` means the device is streaming.

## 2. Unreal Engine sample project

> **The Unreal sample project will be published as a ready-to-run `.exe` soon.**
> We are packaging a Windows build of `jusync-uesample` so you can try the
> streaming without installing Unreal Engine, Visual Studio or the JUSYNC
> middleware. The download link will be posted here and will replace this note.
> You will still need an RTX GPU, and the container from part 1 running on the
> same machine. The instructions below are for building the project from source
> in the meantime.

Build and run `jusync-uesample`, which consumes the broker from part 1.

### What you need

| | |
|---|---|
| Unreal Engine | **5.8** launcher build, registered as `5.8`; verified on 5.8.4 |
| Visual Studio | 2022 17.14 with the components in the repo's `.vsconfig` (workloads `NativeGame`, `NativeDesktop`, `ManagedDesktop`; MSVC 14.38 and 14.44; Windows 11 SDK 22621) |
| GPU | RTX class. `DefaultEngine.ini` sets `r.RayTracing=True`, DX12 SM6, Virtual Shadow Maps, Substrate, MegaLights |
| Git | with Git LFS; `Content/` is about 13 GB of LFS objects |
| For the middleware | CMake 3.16+, OpenSSL-Win64 |
| Disk | 30 GB or more |

### Getting the project

The Unreal sample project is not public yet. The repository and the packaged
`.exe` will be linked here in the future, so for now there is nothing to clone.

The rest of this section is the build recipe, kept up to date so it works the day
the project is handed over. It assumes Unreal Engine 5.8, Visual Studio 2022 and
Git LFS, and the one submodule is `Plugins/RealtimeMeshComponent`, pinned at
`b8669a0` from upstream `master`.

### Build the middleware

The plugin links `anari_usd_middleware.dll` and its import library. Neither is
tracked by git: `.gitignore` drops `*.dll` and `*.lib` globally. Without them the
plugin still compiles, but `WITH_ANARI_USD_MIDDLEWARE=0` is set and nothing ever
streams.

```powershell
git clone https://github.com/FZJ-JSC/jusync.git
cd jusync
git submodule update --init --recursive

cmake -S . -B build -G "Visual Studio 17 2022" -A x64 `
  -DCMAKE_BUILD_TYPE=Release -DBUILD_TESTS=ON -DENABLE_CUDA=OFF `
  -DOPENSSL_ROOT_DIR="C:/Program Files/OpenSSL-Win64"

cmake --build build --config Release --parallel
```

The output is `build\Release\anari_usd_middleware.dll` and `.lib`. Copy both into
`Plugins\JUSYNC\Source\ThirdParty\AnariUsdMiddleware\Lib\Win64\`.

Nothing else is needed at runtime. The DLL imports only system libraries (`WS2_32`,
`IPHLPAPI`, `KERNEL32`, `ADVAPI32`, MSVC runtime): ZeroMQ is linked statically and
OpenSSL is not imported. Repeat the copy after every fresh clone, because the
destination is gitignored.

CUDA is optional. `-DENABLE_CUDA=ON -DCUDA_ARCHITECTURES=<your arch>` turns on GPU
vertex transforms for large meshes.

### Build the project

```powershell
$ue = "C:\Program Files\Epic Games\UE_5.8\Engine\Build\BatchFiles\Build.bat"

& $ue -projectfiles -project="$PWD\JusyncSampleProject.uproject" -game -rocket -progress
& $ue JusyncSampleProjectEditor Win64 Development -Project="$PWD\JusyncSampleProject.uproject" -WaitMutex
```

Or right-click the `.uproject`, choose **Generate Visual Studio project files**, and
build `Development Editor | Win64`. The game target is `JusyncSampleProject`. Both
targets use `BuildSettingsVersion.V7` and `EngineIncludeOrderVersion.Unreal5_8`.

### Run and connect

The startup map is `/Game/Scene_Warehouse/Maps/Industrial_Warehouse`, the game mode is
`JusyncPlaybackHUDGameMode`. The plugin connects to `tcp://localhost:5556`, which is
exactly what part 1 publishes:

```powershell
docker exec pv-desktop jusync-preset streamlines
docker exec pv-desktop cat /tmp/anari-usd-broker.json   # per-run broker password
```

Then press Play in the editor and enter that password in the spawner's
**Password** field if the sample does not already have it configured.

### If something breaks

- **Missing plugin:** the NVIDIA plugins (`DLSS`, `NIS`, `StreamlineReflex`,
  `StreamlineDLSSG`, `StreamlineDeepDVC`, `DLSSMoviePipelineSupport`) are enabled in
  the `.uproject` but gitignored. Install them for 5.8 or set those entries to
  `false`; the game module guards the code, so disabling them only removes the
  feature.
- **Editor opens, no data:** the middleware binaries are missing. See above.
- **Assets look corrupt:** LFS was skipped. Run `git lfs pull`.
- **Port 5556 not listening:** ParaView is running without ANARI enabled. Set
  `EnableANARI` and `ANARILibrary=usd` on the Render View.

## Contact

| | |
|---|---|
| Thomas George | t.george@fz-juelich.de |
| Jens Henrik Göbbert | j.goebbert@fz-juelich.de |

Jülich Supercomputing Centre, Forschungszentrum Jülich. This page is living: the
download link for the Unreal sample project `.exe` will be added here when the
build is published.
