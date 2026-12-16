#!/bin/sh
# Make `jusync-preset <name>` (the desktop icons / the command line) load the
# preset's STATE instead of only its dataset.
#
# Why this matters
# ----------------
# The state is what carries the ANARI trio (EnableANARI=1, ANARILibrary=usd,
# EnableOSPRay=0). Opening just the .pvd leaves the RenderView on its OpenGL
# default, so:
#   * libanari_library_usd.so is never dlopen()ed - the render is llvmpipe,
#   * the USD device's ZMQ broker never starts, so port 5556 (published as
#     127.0.0.1:5556 by docker-compose.yml) stays closed and whatever consumes
#     the USD stream on the other side sees nothing.
# At container boot the xstartup path already passes --state=<preset>.pvsm, so
# the two ways of starting ParaView disagreed: "docker compose up" had ANARI
# and 5556, "jusync-preset mesh" silently had neither.
#
# The comment in the stock script says a .pvsm cannot restore the reader's
# timestep list, so the animation would never advance. That does not hold for
# this image: libpvtime (LD_PRELOAD) drives vtkPVView::SetViewTime from the
# JUSYNC clock, and the .pvd reader re-reads its full time range from disk when
# the state is loaded. Verified by stepping fast-morph 1 -> 2 -> 3 and diffing
# the rendered frames (identical only when no step actually happened).
#
# The stock script also derives JUSYNC_ANIM_FRAME_INDEX from its dataset
# argument, and the launcher skips --state=...</a> arguments, so the index is
# built here instead; the device uses it to stamp each payload with the
# dataset's own time even when the user skips frames.
#
# Usage: sh patch-jusync-preset.sh [path-to-jusync-preset]
#   idempotent; fails loudly if the stock script no longer has the shape this
#   patch expects, so a future base-image bump cannot land this silently.
set -eu

F="${1:-/usr/local/bin/jusync-preset}"
[ -f "$F" ] || { echo "patch-jusync-preset: no such file: $F" >&2; exit 1; }

if grep -q 'target="--state=\$state"' "$F"; then
    echo "patch-jusync-preset: already patched ($F)"
    exit 0
fi

if ! grep -qx '    target="\$data"' "$F"; then
    echo "patch-jusync-preset: cannot find the stock target=\"\$data\" line in $F" >&2
    echo "  the base image's jusync-preset changed - re-check the patch" >&2
    exit 1
fi

tmp="$F.patch.$$"
# Note the \$ everywhere a shell variable must survive into the output: in an
# awk program $name is a field reference, not a shell variable.
awk '
    BEGIN { skip = 0 }
    !skip && $0 == "    target=\"$data\"" {
        print "    # 6.2 image: load the preset STATE, not the bare dataset. The state is"
        print "    # what carries EnableANARI=1 / ANARILibrary=usd / EnableOSPRay=0;"
        print "    # opening only the dataset leaves the view on OpenGL, the ANARI-USD"
        print "    # device is never dlopen()ed and the ZMQ broker on port 5556 never"
        print "    # starts. See scripts/patch-jusync-preset.sh for the reasoning."
        print "    target=\"--state=$state\""
        print "    if [ -n \"$data\" ]; then"
        print "        # The launcher derives its clock from a dataset argument only, and a"
        print "        # --state= argument is skipped, so build the frame index here."
        print "        _idx=\"/tmp/jusync-frames-$(basename \"$data\").idx\""
        print "        if command -v jusync-frame-index >/dev/null 2>&1 && \\"
        print "           jusync-frame-index \"$data\" \"$_idx\" >/dev/null 2>&1; then"
        print "            JUSYNC_ANIM_FRAME_INDEX=\"$_idx\""
        print "            export JUSYNC_ANIM_FRAME_INDEX"
        print "        fi"
        print "    fi"
        skip = 1
        next
    }
    skip && $0 == "    fi" { skip = 0; next }
    skip { next }
    { print }
' "$F" > "$tmp"

# Never install a script this shell cannot parse, and never one whose body got
# truncated: the four replaced lines are gone, everything else is untouched.
if ! sh -n "$tmp" 2>/dev/null; then
    rm -f "$tmp"
    echo "patch-jusync-preset: generated script does not parse - aborting" >&2
    exit 1
fi
if ! grep -q 'target="--state=\$state"' "$tmp" || \
   ! grep -q '^launch() {' "$tmp" || ! grep -q '^current() {' "$tmp"; then
    rm -f "$tmp"
    echo "patch-jusync-preset: patch did not apply cleanly - aborting" >&2
    exit 1
fi

chmod --reference="$F" "$tmp" 2>/dev/null || chmod 755 "$tmp"
mv "$tmp" "$F"
echo "patch-jusync-preset: patched $F"
