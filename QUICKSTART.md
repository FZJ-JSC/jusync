# Quickstart

Run the ParaView + ANARI-USD streaming container and connect a DaVinCo client to it.
Five minutes, most of it waiting for the pull.

## Install Docker

- **Windows / macOS:** install Docker Desktop from <https://www.docker.com/products/docker-desktop/> and start it.
- **Ubuntu / Debian:**
  ```
  curl -fsSL https://get.docker.com | sh
  sudo usermod -aG docker $USER
  ```
  Log out and back in so the group change applies.
- Check it works: `docker info`

## Pull the image

```
docker pull staticxg7/paraview_anari_usd:6.2-2026-12-14-r5
```

3.05 GB. `:6.2` is the same build today; the dated tag never changes, so pin it.

## Run the container

```
docker run -d --name pv-desktop --restart unless-stopped -p 127.0.0.1:6080:6080 -p 127.0.0.1:5556:5556 staticxg7/paraview_anari_usd:6.2-2026-12-14-r5
```

Two ports, both bound to localhost only: 6080 is the browser desktop, 5556 is the
broker that clients fetch data from.

## Open the desktop

Open <http://localhost:6080/vnc.html> in a browser. You get a Linux desktop.
Double-click **ParaView preset: fast-morph** (or large-cloud, mesh, pathlines,
streamlines). ParaView starts rendering on the ANARI usd device.

A terminal window titled **JUSYNC Broker** pops up by itself. It shows the
endpoint, the **password for this run**, connected clients and transfer rates.
A new password is generated every time the broker starts.

Lost the popup? The password is also in:

```
docker exec pv-desktop cat /tmp/anari-usd-broker.json
```

## Connect from DaVinCo

In DaVinCo: Data Sources panel, add **ANARI Dataset**, then fill in:

| field | value |
|---|---|
| Endpoint | `tcp://localhost:5556` |
| Username | anything, e.g. `maria` (a label, not an account) |
| Password | the run password from the popup |
| Session | leave blank, one is generated |

Confirm. The file list arrives, geometry streams in, and your username shows up
in the broker popup with your transfer rate. Close DaVinCo and the entry
disappears within ~30 s.

Several viewers: run DaVinCo on each machine (separate processes, not PIE windows
in one editor) and connect each with its own username. The broker serves them
all independently.

## Reach it from other machines

By default only localhost can connect. To let other machines on your network or
the internet connect, publish 5556 on all interfaces instead:

```
docker run -d --name pv-desktop --restart unless-stopped -p 127.0.0.1:6080:6080 -p 5556:5556 staticxg7/paraview_anari_usd:6.2-2026-12-14-r5
```

Clients then use `tcp://<this-machine-ip>:5556`. On a cloud VM, also open TCP 5556
in the security group. Keep 6080 on localhost; reach your own desktop with
`ssh -L 6080:localhost:6080 user@<machine-ip>`.

The password keeps strangers out, but the stream itself is **not encrypted**.
For sensitive data, keep 5556 private and give each viewer an SSH tunnel instead:

```
ssh -L 5556:localhost:5556 user@<machine-ip>
```

They connect to `tcp://localhost:5556` and the internet hop is encrypted.
Port 5555 is internal (MPI ranks); never publish it.

## Stop and remove

```
docker stop pv-desktop
docker rm pv-desktop
```

## When something is wrong

- Desktop empty: `docker logs pv-desktop`
- ParaView log: `docker exec pv-desktop tail -50 /tmp/paraview-session.log`
- Broker state as JSON: `docker exec pv-desktop cat /tmp/anari-usd-broker.json`
- No popup terminal: it needs an X display; headless runs skip it. Set
  `ANARI_USD_STATUS_POPUP=0` to disable it everywhere, or unset
  `ANARI_USD_STATUS_FILE` to disable the status file too.