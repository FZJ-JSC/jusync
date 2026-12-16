#!/bin/sh
# Turn the ANARI backend on in every shipped preset state.
#
# Why this exists: a ParaView RenderView renders with OpenGL unless its state
# says otherwise. Three RenderView properties decide it:
#
#   EnableANARI   1 = render through the ANARI pass instead of GL
#   ANARILibrary  which ANARI library to load. It MUST be written out: with an
#                 empty value ParaView 6.2 falls back to "environment" whenever
#                 ANARI_LIBRARY is exported (it always is here), and
#                 anariLoadLibrary("environment") wants a
#                 libanari_library_environment.so that this image does not ship
#                 - the pass then renders nothing and the device is never
#                 dlopen()ed.
#   EnableOSPRay  must be 0; the ANARI widget is disabled while OSPRay is on.
#
# In pv-anari-usd:6.0.9 the only preset carrying this trio was the opalx-fodo
# demo (EnableANARI=1, ANARILibrary=usd). The five presets this image ships
# (fast-morph, large-cloud, mesh, pathlines, streamlines) never set it, so
# shipping them unmodified means every one renders with OpenGL/llvmpipe.
#
# Verified with: grep -ac libanari_library_usd /proc/<paraview-pid>/maps
#   before: 0        after: 5 (device loaded; /tmp/paraview-session.log shows
#   the device's FullScene.usda table)
#
# Usage: sh enable-anari-presets.sh [preset-root]   (default /opt/jusync/presets)
set -eu

ROOT="${1:-/opt/jusync/presets}"
[ -d "$ROOT" ] || { echo "no such preset root: $ROOT" >&2; exit 1; }

changed=0
skipped=0

for pvsm in "$ROOT"/*/*.pvsm; do
    [ -f "$pvsm" ] || continue

    have_enable=0
    have_ospray=0
    have_lib=0
    grep -q 'name="EnableANARI"' "$pvsm" && have_enable=1
    grep -q 'name="EnableOSPRay"' "$pvsm" && have_ospray=1
    grep -q 'name="ANARILibrary"' "$pvsm" && have_lib=1

    if [ "$have_enable" = 1 ] && [ "$have_ospray" = 1 ] && [ "$have_lib" = 1 ]; then
        echo "have    ${pvsm#"$ROOT"/}"
        skipped=$((skipped + 1))
        continue
    fi

    # Insert the missing properties directly inside the RenderView proxy,
    # reusing that proxy's own id so the property ids stay consistent.
    tmp="$pvsm.anari.$$"
    if ! awk -v need_enable="$((1 - have_enable))" \
             -v need_ospray="$((1 - have_ospray))" \
             -v need_lib="$((1 - have_lib))" '
        BEGIN { done = 0 }
        /<Proxy group="views" type="RenderView"/ && !done {
            print
            if (match($0, /id="[0-9]+"/)) {
                id = substr($0, RSTART + 4, RLENGTH - 5)
            } else {
                id = "326"
            }
            if (need_enable) {
                printf "      <Property name=\"EnableANARI\" id=\"%s.EnableANARI\" number_of_elements=\"1\">\n", id
                printf "        <Element index=\"0\" value=\"1\"/>\n"
                printf "        <Domain name=\"bool\" id=\"%s.EnableANARI.bool\"/>\n", id
                printf "      </Property>\n"
            }
            if (need_lib) {
                printf "      <Property name=\"ANARILibrary\" id=\"%s.ANARILibrary\" number_of_elements=\"1\">\n", id
                printf "        <Element index=\"0\" value=\"usd\"/>\n"
                printf "        <Domain name=\"list\" id=\"%s.ANARILibrary.list\">\n", id
                printf "          <String text=\"usd\"/>\n"
                printf "          <String text=\"visrtx\"/>\n"
                printf "          <String text=\"helide\"/>\n"
                printf "          <String text=\"environment\"/>\n"
                printf "        </Domain>\n"
                printf "      </Property>\n"
            }
            if (need_ospray) {
                printf "      <Property name=\"EnableOSPRay\" id=\"%s.EnableOSPRay\" number_of_elements=\"1\">\n", id
                printf "        <Element index=\"0\" value=\"0\"/>\n"
                printf "      </Property>\n"
            }
            done = 1
            next
        }
        { print }
    ' "$pvsm" > "$tmp"; then
        rm -f "$tmp"
        echo "FAILED  ${pvsm#"$ROOT"/}" >&2
        exit 1
    fi

    for want in EnableANARI ANARILibrary; do
        if [ "$(grep -c "name=\"$want\"" "$tmp" || true)" -ne 1 ]; then
            rm -f "$tmp"
            echo "FAILED  ${pvsm#"$ROOT"/} (no RenderView proxy to patch)" >&2
            exit 1
        fi
    done

    mv "$tmp" "$pvsm"
    echo "patched ${pvsm#"$ROOT"/}"
    changed=$((changed + 1))
done

echo "ANARI presets: $changed patched, $skipped already complete"
