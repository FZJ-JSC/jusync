# syntax=docker/dockerfile:1.7
#
# LEGACY RECIPE - not used by default any more.
#
# This one inherits staticxg7/pv-anari-usd:6.0.9. The 6.2 image is built from
# docker/Dockerfile.scratch instead (ubuntu:24.04, nothing inherited). Keep this
# file only to rebuild the old inheritance chain via `build.ps1 -Inherit -Base`.
#
# Build context is this repo root:
#   docker build -f docker/Dockerfile -t paraview_anari_usd:6.2 .
#
# Build args:
#   BASE=staticxg7/pv-anari-usd:6.0.9   PV_VERSION=v6.2.0
#   VTK_COMMIT=a970ec45...              APPLY_VTK_PATCH=1
#   JOBS=8                              PV_USE_PYTHON=OFF
#   KEEP_PV61=1                         PROBE_CONFIGURE_ONLY=0
#   IMAGE_TAG=dev                       IMAGE_CREATED=unknown

ARG BASE=staticxg7/pv-anari-usd:6.0.9

# ==== Stage 1: ParaView 6.2 install tree, against the pinned, patched VTK ===
FROM ${BASE} AS pv-build

ARG PV_VERSION=v6.2.0
ARG VTK_COMMIT=a970ec452229b1a0953684c00ecd9fe612778b8a
ARG APPLY_VTK_PATCH=1
ARG JOBS=8
ARG PV_USE_PYTHON=OFF
# 1 = configure only, no compile (see docs/BUMPING-PARAVIEW.md).
ARG PROBE_CONFIGURE_ONLY=0

ENV DEBIAN_FRONTEND=noninteractive

# Qt6 and the X/GL headers VTK needs. qt6-5compat-dev and xsltproc are
# required by configure, not optional extras.
RUN apt-get update && apt-get install -y --no-install-recommends \
      build-essential cmake ninja-build git ca-certificates pkg-config \
      qt6-base-dev qt6-base-dev-tools qt6-tools-dev qt6-tools-dev-tools \
      libqt6svg6-dev qt6-5compat-dev \
      libgl1-mesa-dev libglu1-mesa-dev libglx-dev libglew-dev \
      libx11-dev libxext-dev libxrender-dev libxt-dev libxft-dev \
      libxi-dev libxcursor-dev libxinerama-dev libxmu-dev libxpm-dev \
      libsm-dev libice-dev libxkbcommon-dev \
      libfreetype-dev libpng-dev libtiff-dev libjpeg-dev zlib1g-dev \
      libexpat1-dev libxml2-dev \
      xsltproc \
      python3-dev \
 && rm -rf /var/lib/apt/lists/*

COPY patches/ /patches/

# QtTesting must be populated even with testing off: CMake declares
# Paraview::qttesting unconditionally when Qt is on. Fail loudly if the VTK
# pin moves, so the patches cannot silently stop describing reality.
RUN set -eux; \
    git clone --depth 1 --branch "${PV_VERSION}" \
        https://gitlab.kitware.com/paraview/paraview.git /src/paraview; \
    git -C /src/paraview submodule update --init --depth 1 VTK; \
    git -C /src/paraview submodule update --init --depth 1 \
        ThirdParty/QtTesting/vtkqttesting; \
    test -f /src/paraview/ThirdParty/QtTesting/vtkqttesting/CMakeLists.txt; \
    pin="$(git -C /src/paraview/VTK rev-parse HEAD)"; \
    echo "ParaView ${PV_VERSION} pins VTK ${pin}"; \
    if [ "${APPLY_VTK_PATCH}" = "1" ]; then \
        if [ "${pin}" != "${VTK_COMMIT}" ]; then \
            echo "ERROR: VTK pin ${pin} != VTK_COMMIT ${VTK_COMMIT}." >&2; \
            echo "       Refresh patches/ or rebuild with --build-arg APPLY_VTK_PATCH=0" >&2; \
            exit 1; \
        fi; \
        for p in /patches/*.patch; do \
            echo "applying ${p}"; \
            git -C /src/paraview/VTK apply --verbose "${p}"; \
        done; \
    else \
        echo "APPLY_VTK_PATCH=0: using VTK ${pin} unpatched"; \
    fi

# PARAVIEW_ENABLE_ANARI=ON is required: the module is declared EXCLUSIVE, so
# VTK_MODULE_ENABLE_VTK_RenderingAnari=YES alone builds without ANARI.
RUN cmake -S /src/paraview -B /build -G Ninja \
      -DCMAKE_BUILD_TYPE=Release \
      -DCMAKE_INSTALL_PREFIX=/opt/pv62 \
      -DCMAKE_PREFIX_PATH=/usr/local \
      -DPARAVIEW_USE_QT=ON \
      -DPARAVIEW_USE_PYTHON="${PV_USE_PYTHON}" \
      -DPARAVIEW_BUILD_EDITION=CANONICAL \
      -DPARAVIEW_ENABLE_ANARI=ON \
      -DPARAVIEW_ENABLE_WEB=OFF \
      -DPARAVIEW_USE_MPI=OFF \
      -DPARAVIEW_ENABLE_EXAMPLES=OFF \
      -DPARAVIEW_BUILD_TESTING=OFF \
      -DBUILD_TESTING=OFF \
      -DVTK_USE_MPI=OFF \
      -DVTK_BUILD_TESTING=OFF

RUN if [ "${PROBE_CONFIGURE_ONLY}" = "1" ]; then \
        echo "PROBE_CONFIGURE_ONLY=1: configured, skipping compile and install"; \
    else \
        cmake --build /build -j "${JOBS}"; \
    fi

RUN if [ "${PROBE_CONFIGURE_ONLY}" = "1" ]; then \
        mkdir -p /opt/pv62/lib; \
    else \
        cmake --install /build && rm -rf /build /src/paraview; \
    fi

# libpvtime: LD_PRELOAD bridge that answers the ANARI mapper node's
# DATA_TIME_STEP lookup with ParaView's animation time.
COPY docker/pvtime.cpp /src/pvtime.cpp
RUN g++ -O2 -shared -fPIC -o /opt/pv62/lib/libpvtime.so /src/pvtime.cpp -ldl \
 && test -f /opt/pv62/lib/libpvtime.so

# ==== Stage 2: runtime = 6.0.9 + /opt/pv62 =================================
FROM ${BASE}

ARG KEEP_PV61=1
ARG IMAGE_TAG=dev
ARG IMAGE_CREATED=unknown

COPY --from=pv-build /opt/pv62 /opt/pv62

# Repo-owned scripts; 6.0.9 shipped its copies inside /opt/pv61.
COPY docker/anari-env.sh             /opt/pv62/anari-env.sh
COPY docker/start-paraview-anari.sh  /opt/pv62/start-paraview-anari.sh
COPY docker/desktop/start-paraview.sh /root/Desktop/start-paraview.sh
COPY scripts/enable-anari-presets.sh /opt/pv62/enable-anari-presets.sh
COPY scripts/patch-jusync-preset.sh  /opt/pv62/patch-jusync-preset.sh
COPY scripts/patch-entrypoint-ports.sh /opt/pv62/patch-entrypoint-ports.sh

# Retarget inherited scripts, drop opalx-fodo, then:
#  - enable-anari-presets  gives every preset the ANARI trio (the dropped
#    opalx-fodo was the only one that carried EnableANARI/ANARILibrary=usd)
#  - patch-jusync-preset   loads the .pvsm, not the .pvd, so a preset switch
#    keeps ANARI and the 5556 broker
#  - patch-entrypoint-ports makes VNC/noVNC overridable; 5556 stays fixed
#    inside because the device hard-codes it
# CRLF is stripped first: a \r shebang makes the scripts fail to exec.
RUN set -eux; \
    for f in /opt/pv62/anari-env.sh /opt/pv62/start-paraview-anari.sh \
             /root/Desktop/start-paraview.sh /opt/pv62/enable-anari-presets.sh \
             /opt/pv62/patch-jusync-preset.sh \
             /opt/pv62/patch-entrypoint-ports.sh; do \
        sed -i 's/\r$//' "$f"; \
    done; \
    chmod +x /opt/pv62/anari-env.sh /opt/pv62/start-paraview-anari.sh \
             /root/Desktop/start-paraview.sh /opt/pv62/enable-anari-presets.sh \
             /opt/pv62/patch-jusync-preset.sh \
             /opt/pv62/patch-entrypoint-ports.sh; \
    for f in /usr/local/bin/paraview \
             /usr/local/bin/pvserver \
             /usr/local/bin/jusync-preset \
             /usr/local/bin/jusync-xstartup \
             /usr/local/bin/anari-env.sh \
             /etc/profile.d/jusync-anari.sh \
             /root/Desktop/jusync-paraview.desktop; do \
        if [ -f "$f" ]; then sed -i 's|/opt/pv61|/opt/pv62|g' "$f"; fi; \
    done; \
    rm -rf /opt/jusync/presets/opalx-fodo; \
    sh /opt/pv62/enable-anari-presets.sh /opt/jusync/presets; \
    sh /opt/pv62/patch-jusync-preset.sh /usr/local/bin/jusync-preset; \
    sh /opt/pv62/patch-entrypoint-ports.sh /usr/local/bin/entrypoint.sh; \
    if [ "${KEEP_PV61}" = "0" ]; then rm -rf /opt/pv61; fi

# PVDIR selects the tree; JUSYNC_PRESET replaces the dropped opalx-fodo.
ENV PVDIR=/opt/pv62
ENV JUSYNC_PRESET=fast-morph

LABEL org.opencontainers.image.title="paraview_anari_usd" \
      org.opencontainers.image.version="${IMAGE_TAG}" \
      org.opencontainers.image.created="${IMAGE_CREATED}" \
      org.opencontainers.image.description="ParaView 6.2.0 (VTK 9.7.1 + MR !13830 ANARI time-step backport) on the ANARI-USD device, with the VNC desktop, all nine ANARI examples and the presets of pv-anari-usd:6.0.9 (opalx-fodo demo removed)"

CMD ["sleep", "infinity"]
