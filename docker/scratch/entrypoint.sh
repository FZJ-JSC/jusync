#!/bin/bash
# Starts the VNC desktop + noVNC gateway, then execs the container command.
set -e

# Overridable: docker run -e NOVNC_PORT=8080 -p 8080:8080 ...
VNC_DISP="${VNC_DISP:-:1}"
VNC_PORT="${VNC_PORT:-5901}"
NOVNC_PORT="${NOVNC_PORT:-6080}"

mkdir -p /root/.vnc /work /tmp/.X11-unix

# Clear stale X11 runtime state. An image committed from a RUNNING container
# bakes /tmp/.X1-lock and /tmp/.X11-unix/X1 into it, and tigervnc then refuses
# to start with ":1 is taken because of /tmp/.X1-lock" on every fresh container.
rm -f /tmp/.X*-lock /tmp/.X11-unix/X*

# VNC password (override with JUSYNC_VNC_PASSWORD).
# NOTE: Ubuntu 24.04's tigervnc packages no longer ship vncpasswd; fall back
# to unauthenticated VNC on this throwaway Xvnc. run.ps1 / docker-compose bind
# the mapped ports to 127.0.0.1, so only this machine can reach the desktop.
VNC_SEC=vncauth
if command -v vncpasswd >/dev/null 2>&1; then
    echo "${JUSYNC_VNC_PASSWORD:-jusync}" | vncpasswd -f > /root/.vnc/passwd
    chmod 600 /root/.vnc/passwd
else
    echo "[entrypoint] vncpasswd unavailable (tigervnc on noble) - VNC auth off, relying on 127.0.0.1 port binding" >&2
    VNC_SEC=none
fi

cat > /root/.vnc/config <<EOF
geometry=${JUSYNC_VNC_RESOLUTION:-1600x900x24}
depth=24
localhost=yes
securitytypes=${VNC_SEC}
EOF

# Session startup: the baked script is the single source of truth. It sources
# anari-env.sh (ANARI forced to usd), starts fluxbox + xterm, then launches the
# PACKAGED launcher on a preset state file.
#
# It has to be installed at BOTH paths. Older TigerVNC builds run
# ~/.vnc/Xstartup, but the tigervnc on noble ships /etc/X11/Xtigervnc-session,
# which execs /etc/X11/Xsession, which honours the executable ~/.xsession and
# ignores Xstartup entirely. Installing only Xstartup left the desktop as a
# bare fluxbox (started by the x-window-manager fallback) with no renderer -
# and the old inline heredoc below is also why.
XSTARTUP=/usr/local/bin/jusync-xstartup
if [ -x "$XSTARTUP" ]; then
    install_session() {
        cp "$XSTARTUP" "$1"
        chmod +x "$1"
    }
    install_session /root/.vnc/Xstartup
    install_session /root/.xsession
    echo "[entrypoint] session startup: $XSTARTUP -> ~/.vnc/Xstartup + ~/.xsession"
else
    echo "[entrypoint] WARNING: $XSTARTUP missing - desktop will have no ParaView" >&2
    cat > /root/.vnc/Xstartup <<'EOF'
#!/bin/sh
fluxbox &
xterm -geometry 100x30+10+10 -title jusync-console &
EOF
    chmod +x /root/.vnc/Xstartup
    # Xsession kills the VNC server when the session process exits, so the
    # fallback has to block as well.
    cp /root/.vnc/Xstartup /root/.xsession
    printf '\nwhile :; do sleep 3600; done\n' >> /root/.xsession
    chmod +x /root/.xsession
fi

# The preset the session should show. Written by jusync-preset, read by
# Xstartup; kept across restarts of the same container so "last preset wins".
mkdir -p /opt/jusync
if [ -n "${JUSYNC_PRESET:-}" ]; then
    printf '%s\n' "$JUSYNC_PRESET" > /opt/jusync/current
fi
echo "[entrypoint] preset=$([ -f /opt/jusync/current ] && cat /opt/jusync/current || echo '(first installed)') autostart=${JUSYNC_AUTOSTART_PV:-1}"

vncserver ${VNC_DISP} -rfbport ${VNC_PORT} \
    ${JUSYNC_VNC_RESOLUTION:+-geometry ${JUSYNC_VNC_RESOLUTION}} || {
        echo "[entrypoint] VNC failed to start; continuing headless" >&2
    }

DISPLAY=${VNC_DISP} xsetroot -cursor_name left_ptr 2>/dev/null || true

# noVNC browser gateway (http://localhost:6080/vnc.html)
if [ "${JUSYNC_NOVNC:-1}" = "1" ]; then
    websockify --web=/usr/share/novnc/ ${NOVNC_PORT} localhost:${VNC_PORT} >/tmp/websockify.log 2>&1 &
fi

# Only claim the desktop is up when the X socket actually exists. This echo ran
# unconditionally before, so a failed VNC start still logged "desktop :1 -> VNC
# 5901" and a headless container looked healthy.
if [ ! -e "/tmp/.X11-unix/X${VNC_DISP#:}" ]; then
    echo "[entrypoint] WARNING: no X socket for ${VNC_DISP} - desktop unavailable" >&2
elif [ "$VNC_SEC" = vncauth ]; then
    echo "[entrypoint] desktop ${VNC_DISP} -> VNC ${VNC_PORT}, noVNC http://localhost:${NOVNC_PORT}/vnc.html (password: ${JUSYNC_VNC_PASSWORD:-jusync})"
else
    echo "[entrypoint] desktop ${VNC_DISP} -> VNC ${VNC_PORT} (no auth), noVNC http://localhost:${NOVNC_PORT}/vnc.html"
fi

# Optional keep-up mode: never let the container die with the command.
if [ "${JUSYNC_KEEPUP:-0}" = "1" ]; then
    "$@" || true
    echo "[entrypoint] command exited; JUSYNC_KEEPUP=1 -> staying up (docker exec -it <c> bash)"
    tail -f /dev/null
else
    exec "$@"
fi
