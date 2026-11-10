# ANARI environment for interactive shells in pv-anari-usd.
#
# Sourcing the shared file (instead of repeating exports) is what keeps
# `docker exec -it <c> bash` behaving exactly like the VNC desktop: ANARI is
# forced to the usd device, GC is off, RawGeo streaming is on.
if [ -f /opt/pv62/anari-env.sh ]; then
    . /opt/pv62/anari-env.sh
fi

# Convenience entry points. The launcher must be the packaged one - a bare
# `paraview` skips the device staging and the ANARI env entirely.
alias paraview-anari='${PVDIR:-/opt/pv62}/start-paraview-anari.sh'
alias pv-presets='jusync-preset'
alias pv-anari-env='sh /opt/pv62/anari-env.sh'
