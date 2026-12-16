#!/bin/sh
# Single source of truth for the ANARI + RawGeo environment in pv-anari-usd.
#
# EVERY entry point that can start a renderer sources this file:
#   * /root/.vnc/Xstartup        (the VNC desktop autostart)
#   * /opt/pv62/start-paraview-anari.sh (the packaged launcher)
#   * /usr/local/bin/jusync-preset      (preset switcher)
#   * /etc/profile.d/jusync-anari.sh    (interactive shells / docker exec)
#
# so the ANARI device is ALWAYS the 'usd' device.  A stale ANARI_LIBRARY in the
# caller's environment (helide, visgl, ...) used to silently render through a
# different backend; the assignment below is unconditional for that reason.
#
# Usage:   . /opt/pv62/anari-env.sh          (idempotent)
#          sh /opt/pv62/anari-env.sh         (prints the resolved values)

# ---------------------------------------------------------------------------
# ANARI device selection - forced to usd
# ---------------------------------------------------------------------------
if [ -n "${ANARI_LIBRARY:-}" ] && [ "${ANARI_LIBRARY}" != "usd" ]; then
    echo "[anari-env] ANARI_LIBRARY=${ANARI_LIBRARY} -> forcing usd" >&2
fi
ANARI_LIBRARY=usd
export ANARI_LIBRARY

# Where libanari_library_usd.so lives. The image bakes it into /usr/local/lib;
# a caller can point this elsewhere to test a device built outside the image.
ANARI_LIBRARY_DIR="${ANARI_LIBRARY_DIR:-/usr/local/lib}"
ANARI_LIBRARY_PATH="$ANARI_LIBRARY_DIR"
export ANARI_LIBRARY_PATH

# ---------------------------------------------------------------------------
# ParaView tree
# ---------------------------------------------------------------------------
PVDIR="${PVDIR:-/opt/pv62}"
export PVDIR

# The device library dir must precede the ParaView tree: the usd device loads
# libusd_*.so and the ANARI bridge from here at dlopen time.  Rebuilt in order
# and de-duplicated (not just appended) because an inherited LD_LIBRARY_PATH
# already containing /usr/local/lib used to make the whole prepend a no-op,
# leaving the device's dirs behind ParaView's.
#
# USD's own lib dir is listed explicitly instead of relying on the image ENV.
# The Tigervnc session manager starts ~/.xsession with a scrubbed environment
# (no LD_LIBRARY_PATH at all), so on the desktop path the inherited value is
# gone and the device failed with
#   failed to load ANARILibrary 'usd' ... libusd_usdGeom.so: cannot open
# Only the value baked in here survives, hence the explicit USD_LIB_DIR entry.
USD_ROOT="${USD_ROOT:-/opt/usd}"
USD_LIB_DIR="${USD_LIB_DIR:-${USD_ROOT}/lib}"
export USD_ROOT USD_LIB_DIR

_anari_libpath=""
_anari_old_ifs=$IFS
IFS=:
for _anari_dir in "$ANARI_LIBRARY_DIR" "$USD_LIB_DIR" "$PVDIR/lib" /usr/local/lib ${LD_LIBRARY_PATH:-}; do
    [ -n "$_anari_dir" ] || continue
    case ":${_anari_libpath}:" in
        *":${_anari_dir}:"*) ;;
        *) _anari_libpath="${_anari_libpath}${_anari_libpath:+:}${_anari_dir}" ;;
    esac
done
IFS=$_anari_old_ifs
LD_LIBRARY_PATH="$_anari_libpath"
export LD_LIBRARY_PATH
unset _anari_libpath _anari_old_ifs _anari_dir

# Software GL is fine for Storm under Xvnc and removes the flaky GLX path from
# the equation (llvmpipe is deterministic, a real driver on a headless server
# is not).
LIBGL_ALWAYS_SOFTWARE=1
export LIBGL_ALWAYS_SOFTWARE

# The device tears down and rebuilds its internal USD scene on every commit.
# ParaView commits per frame, so a leak-free run needs the collector off, or the
# heap aborts a few seconds in (exit 139 with no stack).
ANARI_USD_DISABLE_GC=${ANARI_USD_DISABLE_GC:-1}
export ANARI_USD_DISABLE_GC

# ---------------------------------------------------------------------------
# JUSYNC RawGeo time-sample streaming
# ---------------------------------------------------------------------------
JUSYNC_RAWGEO=${JUSYNC_RAWGEO:-1}
JUSYNC_RAWGEO_IDLE_FRAMES=${JUSYNC_RAWGEO_IDLE_FRAMES:-0}
# Curves (VTK_LINE cells) travel a different code path in the device. It is
# opt-in: only the streamlines preset wants it, and a leftover 1 would push
# every animated mesh through the curve path.
JUSYNC_RAWGEO_CURVES=${JUSYNC_RAWGEO_CURVES:-0}
JUSYNC_RAWGEO_CURVE_SUBSETS=${JUSYNC_RAWGEO_CURVE_SUBSETS:-4}
# Interactive sessions keep every point; a preset may raise this if needed.
# PV_STRIDE is the documented per-launch override.
JUSYNC_RAWGEO_STRIDE=${PV_STRIDE:-${JUSYNC_RAWGEO_STRIDE:-1}}
JUSYNC_ANIM_FPS=${JUSYNC_ANIM_FPS:-4}
JUSYNC_ANIM_DT=${JUSYNC_ANIM_DT:-0.25}
JUSYNC_ANIM_PUBLISH_HZ=${JUSYNC_ANIM_PUBLISH_HZ:-3}
JUSYNC_ANIM_MAXSAMPLES=${JUSYNC_ANIM_MAXSAMPLES:-24}
export JUSYNC_RAWGEO JUSYNC_RAWGEO_IDLE_FRAMES JUSYNC_RAWGEO_CURVES \
       JUSYNC_RAWGEO_CURVE_SUBSETS JUSYNC_RAWGEO_STRIDE \
       JUSYNC_ANIM_FPS JUSYNC_ANIM_DT JUSYNC_ANIM_PUBLISH_HZ \
       JUSYNC_ANIM_MAXSAMPLES

# ---------------------------------------------------------------------------
# Optional broker status popup
# ---------------------------------------------------------------------------
# With this set, the ANARI-USD broker writes a JSON snapshot once per second
# and pops an xterm dashboard (jusync-broker-watch) as soon as it initializes,
# i.e. the first render on the usd device. Disable the popup with
# ANARI_USD_STATUS_POPUP=0, or everything by unsetting ANARI_USD_STATUS_FILE.
ANARI_USD_STATUS_FILE=${ANARI_USD_STATUS_FILE:-/tmp/anari-usd-broker.json}
export ANARI_USD_STATUS_FILE

# ---------------------------------------------------------------------------
# Executed directly: print what a renderer would see (diagnostics).
# ---------------------------------------------------------------------------
if [ "${0##*/}" = "anari-env.sh" ]; then
    echo "ANARI_LIBRARY       = ${ANARI_LIBRARY}"
    echo "ANARI_LIBRARY_PATH  = ${ANARI_LIBRARY_PATH}"
    echo "ANARI_USD_DISABLE_GC= ${ANARI_USD_DISABLE_GC}"
    echo "PVDIR               = ${PVDIR}"
    echo "USD_LIB_DIR         = ${USD_LIB_DIR}"
    echo "LD_LIBRARY_PATH     = ${LD_LIBRARY_PATH}"
    echo "JUSYNC_RAWGEO       = ${JUSYNC_RAWGEO} (curves=${JUSYNC_RAWGEO_CURVES}, stride=${JUSYNC_RAWGEO_STRIDE})"
    echo "JUSYNC_ANIM         = fps=${JUSYNC_ANIM_FPS} dt=${JUSYNC_ANIM_DT} publish=${JUSYNC_ANIM_PUBLISH_HZ} maxsamples=${JUSYNC_ANIM_MAXSAMPLES}"
    echo "JUSYNC_PRESET       = ${JUSYNC_PRESET:-<unset>}"
    for f in "${ANARI_LIBRARY_DIR}/libanari_library_usd.so"; do
        [ -f "$f" ] && { echo "device              = $f"; break; }
    done
fi
