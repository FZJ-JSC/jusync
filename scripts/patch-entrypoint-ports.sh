#!/bin/sh
# Make the desktop's ports overridable from the environment.
#
# Today the base image hard-codes them at the top of /usr/local/bin/entrypoint.sh:
#
#     VNC_DISP=:1
#     VNC_PORT=5901
#     NOVNC_PORT=6080
#
# and then uses them for `vncserver -rfbport ${VNC_PORT}` and
# `websockify ${NOVNC_PORT} localhost:${VNC_PORT}`. A pulled image therefore
# always listens on 6080/5901 inside, and the only thing a user can move is the
# host side of the mapping ("-p 6081:6080"), which breaks as soon as the
# container is also given the number it should listen on.
#
# With this patch all three honour the environment, defaults unchanged:
#
#     docker run -e NOVNC_PORT=8080 -p 8080:8080 ...      # works
#     docker compose with NOVNC_PORT=8080 in .env         # works
#
# 5556 is deliberately NOT here: the ANARI-USD device creates its ZMQ broker on
# a hard-coded 5556 (it reads no port variable), so inside the container it is
# fixed. Only the host side of that mapping can move - see docker-compose.yml.
#
# Usage: sh patch-entrypoint-ports.sh [path-to-entrypoint.sh]
#   idempotent; fails loudly if the base image's block is not where the patch
#   expects it, so a base-image bump cannot land this silently.
set -eu

F="${1:-/usr/local/bin/entrypoint.sh}"
[ -f "$F" ] || { echo "patch-entrypoint-ports: no such file: $F" >&2; exit 1; }

if grep -q '^NOVNC_PORT="\${NOVNC_PORT:-6080}"$' "$F"; then
    echo "patch-entrypoint-ports: already patched ($F)"
    exit 0
fi

if ! grep -qx 'NOVNC_PORT=6080' "$F" || ! grep -qx 'VNC_PORT=5901' "$F" || \
   ! grep -qx 'VNC_DISP=:1' "$F"; then
    echo "patch-entrypoint-ports: the hard-coded port block is gone from $F" >&2
    echo "  the base image's entrypoint changed - re-check the patch" >&2
    exit 1
fi

tmp="$F.patch.$$"
awk '
    {
        if (!done && $0 == "VNC_DISP=:1") {
            print "# Overridable: docker run -e NOVNC_PORT=8080 -p 8080:8080 ..."
            print "VNC_DISP=\"${VNC_DISP:-:1}\""
            print "VNC_PORT=\"${VNC_PORT:-5901}\""
            print "NOVNC_PORT=\"${NOVNC_PORT:-6080}\""
            done = 1
            skipping = 1
            next
        }
        if (skipping && ($0 == "VNC_PORT=5901" || $0 == "NOVNC_PORT=6080")) { next }
        if (skipping) { skipping = 0 }
        { print }
    }
' "$F" > "$tmp"

if ! bash -n "$tmp" 2>/dev/null; then
    rm -f "$tmp"
    echo "patch-entrypoint-ports: generated entrypoint does not parse - aborting" >&2
    exit 1
fi
if ! grep -q '^NOVNC_PORT="\${NOVNC_PORT:-6080}"$' "$tmp" || \
   ! grep -q 'websockify --web=/usr/share/novnc/ ${NOVNC_PORT}' "$tmp"; then
    rm -f "$tmp"
    echo "patch-entrypoint-ports: patch did not apply cleanly - aborting" >&2
    exit 1
fi

chmod --reference="$F" "$tmp" 2>/dev/null || chmod 755 "$tmp"
mv "$tmp" "$F"
echo "patch-entrypoint-ports: patched $F"
