#!/bin/sh
# Automated checks for the paraview_anari_usd image.
#
# Run inside the container (see scripts/verify.ps1):
#   docker run --rm -v "$PWD/scripts/verify.sh:/verify.sh:ro" \
#       --entrypoint sh paraview_anari_usd:6.2 /verify.sh
#
# Exit code 0 = every automated check passed. The one thing this cannot check
# is the actual reason the image exists - stepping fast-morph 1 -> 2 -> 3 and
# watching the geometry move - so that stays a manual step.

set -u
fail=0
ok()   { printf '  PASS  %s\n' "$1"; }
bad()  { printf '  FAIL  %s\n' "$1"; fail=1; }

PVDIR="${PVDIR:-/opt/pv62}"

printf '\n1. ParaView version\n'
# The image sets DISPLAY=:1 for the VNC desktop. Outside a running X server Qt
# aborts ("could not connect to display"); --version needs no window, so give
# it the offscreen platform and clear DISPLAY.
v="$(DISPLAY= QT_QPA_PLATFORM=offscreen "$PVDIR/bin/paraview" --version 2>&1 \
     | tr -d '\r' | grep -v '^QStandardPaths:')"
case "$v" in
  "paraview version 6.2"*) ok "$v" ;;
  *) bad "unexpected version: $v" ;;
esac

printf '\n2. ANARI backend is compiled in\n'
anari="$(ls "$PVDIR"/lib/libvtkRenderingAnari* 2>/dev/null | head -1)"
if [ -n "$anari" ]; then
  ok "module present: ${anari##*/}"
else
  bad "no libvtkRenderingAnari* in $PVDIR/lib - PARAVIEW_ENABLE_ANARI was not on"
fi

printf '\n3. the patched ANARI code is in that module\n'
if [ -n "$anari" ]; then
  # grep, not nm: the runtime image has no binutils, and dynsym names are
  # plain strings in the file.
  #
  # What is deliberately NOT checked here: the MR !13830 time-step change.
  # It replaces vtkActor::GetMTime() with GetRedrawMTime(), and both are
  # virtual, so the call goes through the vtable and no symbol - neither the
  # mangled name nor a PLT entry - ever appears in this module. Grepping for
  # it gives a false negative on a correctly patched build. The patch is
  # enforced where it can be: the Dockerfile refuses to build unless
  # `git apply` of patches/ succeeds, and the behaviour is checked by stepping
  # fast-morph (see the last line of this script).
  if grep -qa 'vtkAnariPolyDataMapperNode' "$anari"; then
    ok "vtkAnariPolyDataMapperNode present"
  else
    bad "vtkAnariPolyDataMapperNode missing from the ANARI module"
  fi
  if grep -qa 'libanari.so.0' "$anari"; then
    ok "module links against libanari.so.0"
  else
    bad "module has no libanari.so.0 NEEDED entry - built without the SDK"
  fi
  # Only present in the 0003 (ANARI 0.16) port of vtkAnariLightNode.cxx.
  # Grep for the extension name, not "KHR_LIGHT_PRIMARY_VISIBILITY::visible":
  # the linker merges string suffixes, and the bytes on disk are actually
  #   "... light visibility (KHR_LIGHT_PRIMARY_VISIBILITY:ILITY::visible)."
  # so the full literal is not contiguous and the longer pattern is a false
  # negative on a correctly patched build.
  if grep -qa 'KHR_LIGHT_PRIMARY_VISIBILITY' "$anari"; then
    ok "ANARI 0.16 light-extension adaptation compiled in"
  else
    bad "light-extension adaptation missing - patch 0003 is not in this build"
  fi
fi

printf '\n4. libpvtime can still resolve its hooks\n'
pvtime="$PVDIR/lib/libpvtime.so"
if [ -f "$pvtime" ]; then
  ok "present: $pvtime"
else
  bad "missing: $pvtime (the launcher preloads it)"
fi

found_setviewtime=""
for so in "$PVDIR"/lib/libparaview.so* "$PVDIR"/lib/libvtkRemotingViews*.so*; do
  [ -f "$so" ] || continue
  if grep -qa '_ZN9vtkPVView11SetViewTimeEd' "$so"; then
    found_setviewtime="$so"
    break
  fi
done
if [ -n "$found_setviewtime" ]; then
  ok "vtkPVView::SetViewTime(double) found in ${found_setviewtime##*/}"
else
  bad "vtkPVView::SetViewTime(double) not found - pvtime would be a no-op"
fi
if grep -qa '_ZN14vtkInformation3HasEP23vtkInformationDoubleKey' \
    "$PVDIR"/lib/libvtkCommonCore*.so* 2>/dev/null; then
  ok "vtkInformation::Has(vtkInformationDoubleKey*) mangling unchanged"
else
  bad "vtkInformation::Has mangling changed - update docker/pvtime.cpp"
fi

printf '\n5. self-contained, and nothing points at the 6.1 tree\n'
if [ -d /opt/pv61 ]; then
  bad "/opt/pv61 still exists - this image must not carry the old tree"
else
  ok "/opt/pv61 absent (nothing inherited)"
fi
hits="$(grep -rl /opt/pv61 /usr/local/bin /etc/profile.d /root/Desktop 2>/dev/null)"
if [ -z "$hits" ]; then
  ok "no /opt/pv61 references in scripts"
else
  bad "still referencing /opt/pv61:"
  printf '        %s\n' $hits
fi
if [ "$PVDIR" = "/opt/pv62" ]; then
  ok "PVDIR=$PVDIR"
else
  bad "PVDIR=$PVDIR, expected /opt/pv62 (the image sets it)"
fi

printf '\n6. presets, examples, device\n'
p=/opt/jusync/presets
n=$(ls -1 "$p" 2>/dev/null | wc -l)
if [ "$n" -ge 5 ]; then ok "$n presets in $p"; else bad "only $n presets in $p"; fi
for want in streamlines large-cloud fast-morph mesh pathlines; do
  [ -d "$p/$want" ] || bad "preset missing: $want"
done
if [ -d "$p/opalx-fodo" ]; then
  bad "opalx-fodo is still present - the runtime stage should have dropped it"
else
  ok "opalx-fodo dropped (demo series, not shipped)"
fi
# A preset only renders through ANARI if its RenderView state says so. Without
# all three of these the view renders with OpenGL and the USD device is never
# even dlopen()ed - which is exactly what happened when opalx-fodo (the only
# preset that carried them) was dropped.
for f in "$p"/*/*.pvsm; do
  [ -f "$f" ] || continue
  name=$(basename "$(dirname "$f")")
  if grep -q 'name="EnableANARI"' "$f"; then
    ok "$name: EnableANARI present"
  else
    bad "$name: no EnableANARI in the state - this preset renders with OpenGL"
  fi
  if grep -A1 'name="ANARILibrary"' "$f" | grep -q 'value="usd"'; then
    ok "$name: ANARILibrary=usd"
  else
    bad "$name: ANARILibrary is not usd - 6.2 falls back to 'environment'"
  fi
done
# The scripts are copied from a Windows checkout; a CRLF shebang is exec'd as
# "not found" and leaves the desktop without ParaView.
crlf=""
for f in /opt/pv62/anari-env.sh /opt/pv62/start-paraview-anari.sh \
         /usr/local/bin/entrypoint.sh /usr/local/bin/jusync-xstartup \
         /usr/local/bin/jusync-preset /usr/local/bin/paraview \
         /root/Desktop/start-paraview.sh; do
  [ -f "$f" ] || continue
  if od -c "$f" | grep -q '\\r'; then
    crlf="$crlf $f"
  fi
done
if [ -z "$crlf" ]; then
  ok "launcher scripts are LF (no CRLF shebangs)"
else
  bad "CRLF line endings in:$crlf"
fi
e=$(ls -1 /usr/local/bin/anari* 2>/dev/null | grep -v '/anari-env\.sh$' | wc -l)
if [ "$e" -ge 9 ]; then
  ok "$e anari* example binaries"
else
  bad "only $e anari* binaries in /usr/local/bin"
fi
if [ -f /usr/local/lib/libanari_library_usd.so ]; then
  ok "ANARI-USD device present"
else
  bad "libanari_library_usd.so missing"
fi

printf '\n7. runtime patches baked into the image\n'
# Without this patch a pulled image always listens on 6080/5901 inside, so
# `docker run -e NOVNC_PORT=8080 -p 8080:8080` publishes a port nobody listens
# on. The pattern includes the default, so it also proves the fallback is the
# number compose publishes when .env is absent.
if grep -qx 'NOVNC_PORT="${NOVNC_PORT:-6080}"' /usr/local/bin/entrypoint.sh \
    2>/dev/null; then
  ok "entrypoint honours NOVNC_PORT (default 6080)"
else
  bad "entrypoint still hard-codes NOVNC_PORT - -e NOVNC_PORT=... would not work"
fi
if grep -qx 'VNC_PORT="${VNC_PORT:-5901}"' /usr/local/bin/entrypoint.sh \
    2>/dev/null; then
  ok "entrypoint honours VNC_PORT (default 5901)"
else
  bad "entrypoint still hard-codes VNC_PORT - a second container cannot move it"
fi
# The stock switcher opens the .pvd, which throws away EnableANARI and stops the
# USD device's ZMQ broker (port 5556). Only the patched one passes --state=.
if grep -q 'target="--state=\$state"' /usr/local/bin/jusync-preset 2>/dev/null; then
  ok "jusync-preset loads the preset state (ANARI + 5556 survive a switch)"
else
  bad "jusync-preset opens the dataset - switching presets drops ANARI and 5556"
fi

printf '\n8. the desktop path can actually load the device\n'
# Tigervnc starts ~/.xsession with a scrubbed environment: no LD_LIBRARY_PATH at
# all. If anari-env.sh relies on the inherited value, the device cannot find
# libusd_*.so and the broker on 5556 never binds - which happened on this build.
# Source it exactly the way the session does, with an empty environment.
scrubbed="$(env -i PATH=/usr/bin:/bin /bin/sh -c \
            '. /opt/pv62/anari-env.sh >/dev/null 2>&1; printf %s "$LD_LIBRARY_PATH"')"
case ":${scrubbed}:" in
  *":/opt/usd/lib:"*)
    ok "anari-env.sh puts /opt/usd/lib on LD_LIBRARY_PATH with no inherited env" ;;
  *)
    bad "anari-env.sh lost /opt/usd/lib: LD_LIBRARY_PATH=$scrubbed (usd device will not load)" ;;
esac
if [ -f /opt/usd/lib/libusd_usdGeom.so ]; then
  ok "OpenUSD shared libs installed (/opt/usd/lib)"
else
  bad "/opt/usd/lib/libusd_usdGeom.so missing - the device has nothing to link against"
fi
# The desktop is bare by default: a crash stays visible instead of being
# respawned. Nobody should be surprised by a renderer at start-up.
if [ "${JUSYNC_AUTOSTART_PV:-}" = "0" ]; then
  ok "JUSYNC_AUTOSTART_PV=0 (desktop starts bare)"
else
  bad "JUSYNC_AUTOSTART_PV=${JUSYNC_AUTOSTART_PV:-unset}, expected 0"
fi

printf '\n'
if [ "$fail" -eq 0 ]; then
  printf 'all automated checks passed\n'
  printf 'still manual: start a preset, step 1 -> 2 -> 3, the geometry must change\n'
else
  printf 'verification FAILED\n'
fi
exit "$fail"
