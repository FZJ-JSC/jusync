# syntax=docker/dockerfile:1.7
#
# paraview_anari_usd 6.2 - built from scratch on ubuntu:24.04.
#
# Nothing is inherited: the OS packages, OpenUSD, the ANARI SDK, the ANARI-USD
# device, the nine example binaries, ParaView 6.2, the five streaming presets
# and the VNC desktop are all produced here.
#
#   docker build -f docker/Dockerfile.scratch -t paraview_anari_usd:6.2 .
#
# Pins (all overridable with --build-arg):
#   USD_COMMIT      363a7c8d  OpenUSD v25.11
#   ANARI_COMMIT    7534bd26  ANARI-SDK v0.16.0
#   ANARI_USD_COMMIT a073c9f  staticx-g7/ANARI-USD feat/rawgeo-v3-curves
#   PV_VERSION      v6.2.0    ParaView (VTK pin guarded against the patches below)

ARG UBUNTU=ubuntu:24.04

# ==== Stage 1: runtime system =============================================
FROM ${UBUNTU} AS sys

ENV DEBIAN_FRONTEND=noninteractive \
    LANG=C.UTF-8

# Runtime-only packages: the desktop, the X/GL stack, Qt6 runtime, the device's
# shared-library dependencies and python3 (preset generator, anari*.py tools).
RUN apt-get update && apt-get install -y --no-install-recommends \
      ca-certificates tzdata \
      tigervnc-standalone-server tigervnc-common novnc websockify \
      fluxbox tint2 picom xterm feh imagemagick fonts-inter librsvg2-bin \
      dbus-x11 x11-utils x11-xserver-utils xauth \
      libgl1 libglu1-mesa libgl1-mesa-dri mesa-utils \
      libx11-6 libxext6 libxrender1 libxt6t64 libxft2 libxi6 libxcursor1 \
      libxinerama1 libxmu6 libxpm4 libsm6 libice6 libxkbcommon0 \
      libxkbcommon-x11-0 \
      libfreetype6 libpng16-16t64 libtiff6 libjpeg8 zlib1g libexpat1 libxml2 \
      libqt6core6t64 libqt6gui6t64 libqt6widgets6t64 libqt6opengl6t64 \
      libqt6openglwidgets6t64 libqt6network6t64 libqt6sql6t64 libqt6svg6 \
      libqt6help6 libqt6core5compat6 libqt6dbus6t64 qt6-qpa-plugins \
      libtbb12 libimath-3-1-29t64 libzmq5 libssl3t64 libzstd1 \
      libopenmpi3t64 openmpi-bin \
      python3 python3-numpy \
 && rm -rf /var/lib/apt/lists/*

# ==== Stage 2: build toolchain and -dev packages ==========================
FROM sys AS sys-build

RUN apt-get update && apt-get install -y --no-install-recommends \
      build-essential cmake ninja-build git pkg-config python3-dev \
      qt6-base-dev qt6-base-dev-tools qt6-tools-dev qt6-tools-dev-tools \
      libqt6svg6-dev qt6-5compat-dev \
      libgl1-mesa-dev libglu1-mesa-dev libglx-dev libglew-dev \
      libx11-dev libxext-dev libxrender-dev libxt-dev libxft-dev \
      libxi-dev libxcursor-dev libxinerama-dev libxmu-dev libxpm-dev \
      libsm-dev libice-dev libxkbcommon-dev \
      libfreetype-dev libpng-dev libtiff-dev libjpeg-dev zlib1g-dev \
      libexpat1-dev libxml2-dev xsltproc \
      libtbb-dev libimath-dev libzmq3-dev cppzmq-dev libssl-dev libopenmpi-dev libzstd-dev \
 && rm -rf /var/lib/apt/lists/*

# ==== Stage 3: OpenUSD 25.11 ==============================================
FROM sys-build AS usd-build

ARG USD_REPO=https://github.com/PixarAnimationStudios/OpenUSD.git
ARG USD_TAG=v25.11
ARG USD_COMMIT=363a7c8da8d1937072a5f0989e91faf72eb1fa76
ARG JOBS=8

RUN set -eux; \
    git clone --depth 1 --branch "${USD_TAG}" "${USD_REPO}" /src/usd; \
    got="$(git -C /src/usd rev-parse HEAD)"; \
    [ "$got" = "${USD_COMMIT}" ] || { \
        echo "ERROR: OpenUSD ${USD_TAG} is ${got}, expected ${USD_COMMIT}" >&2; exit 1; }

# Core libraries only: the device is a USD writer and needs no imaging, no
# Python bindings and no usdview. usdcat/usdchecker/usdtree stay installed.
RUN cmake -S /src/usd -B /build -G Ninja \
      -DCMAKE_INSTALL_PREFIX=/opt/usd \
      -DCMAKE_BUILD_TYPE=Release \
      -DPXR_BUILD_IMAGING=OFF \
      -DPXR_BUILD_USD_IMAGING=OFF \
      -DPXR_BUILD_USDVIEW=OFF \
      -DPXR_BUILD_TESTS=OFF \
      -DPXR_BUILD_EXAMPLES=OFF \
      -DPXR_BUILD_TUTORIALS=OFF \
      -DPXR_BUILD_DOCUMENTATION=OFF \
      -DPXR_BUILD_MONOLITHIC=OFF \
      -DPXR_ENABLE_PYTHON_SUPPORT=OFF \
      -DPXR_ENABLE_OPENVDB_SUPPORT=OFF \
      -DPXR_ENABLE_MATERIALX_SUPPORT=OFF \
      -DTBB_ROOT=/usr \
 && cmake --build /build -j "${JOBS}" \
 && cmake --install /build \
 && mkdir -p /opt/usd/BUILD_INFO \
 && cp /build/CMakeCache.txt /opt/usd/BUILD_INFO/ \
 && rm -rf /build /src/usd

# ==== Stage 4: ANARI SDK 0.16.0 ===========================================
FROM sys-build AS anari-build

ARG ANARI_REPO=https://github.com/KhronosGroup/ANARI-SDK.git
ARG ANARI_TAG=v0.16.0
ARG ANARI_COMMIT=7534bd263d6ff97764eda93d0e1bd6bd2f108c32
ARG JOBS=8

RUN set -eux; \
    git clone --depth 1 --branch "${ANARI_TAG}" "${ANARI_REPO}" /src/anari-sdk; \
    got="$(git -C /src/anari-sdk rev-parse HEAD)"; \
    [ "$got" = "${ANARI_COMMIT}" ] || { \
        echo "ERROR: ANARI-SDK ${ANARI_TAG} is ${got}, expected ${ANARI_COMMIT}" >&2; exit 1; }

# libanari + the debug/helide/sink devices + test scenes; no viewer (needs
# SDL3), no python bindings, no CTS. BUILD_TESTING is ON only because the
# current image ships anariRenderTests, which is built (and installed) by
# tests/render and is part of the nine examples.
RUN cmake -S /src/anari-sdk -B /build -G Ninja \
      -DCMAKE_INSTALL_PREFIX=/usr/local \
      -DCMAKE_BUILD_TYPE=Release \
      -DBUILD_TESTING=ON \
      -DBUILD_EXAMPLES=OFF \
      -DBUILD_VIEWER=OFF \
      -DBUILD_CTS=OFF \
      -DBUILD_CAT=OFF \
      -DBUILD_DEBUG_DEVICE=ON \
      -DBUILD_HELIDE_DEVICE=ON \
      -DBUILD_SINK_DEVICE=ON \
      -DBUILD_HDANARI=OFF \
      -DBUILD_REMOTE_DEVICE=OFF \
      -DBUILD_HELIDE_GPU_DEVICE=OFF \
      -DINSTALL_PYTHON_BINDINGS=OFF \
      -DINSTALL_LEGACY_PYTHON_BINDINGS=OFF \
      -DINSTALL_VIEWER=OFF \
      -DINSTALL_CAT=OFF \
      -DINSTALL_CTS=OFF \
 && cmake --build /build -j "${JOBS}" \
 && cmake --install /build \
 && rm -rf /build /src/anari-sdk

# ==== Stage 5: the ANARI-USD device from the user's repo ==================
# Based on the ANARI SDK stage: the device links libanari and needs its
# headers, and it configures against the OpenUSD tree copied in below.
FROM anari-build AS device-build

COPY --from=usd-build /opt/usd /opt/usd

ARG ANARI_USD_REPO=https://github.com/staticx-g7/ANARI-USD.git
ARG ANARI_USD_BRANCH=feat/rawgeo-v3-curves
ARG ANARI_USD_COMMIT=a073c9f99858420f50e49685bad782d6c99582f1
ARG JOBS=8

RUN set -eux; \
    git clone --depth 1 --branch "${ANARI_USD_BRANCH}" \
        "${ANARI_USD_REPO}" /src/anari-usd; \
    got="$(git -C /src/anari-usd rev-parse HEAD)"; \
    [ "$got" = "${ANARI_USD_COMMIT}" ] || { \
        echo "ERROR: ANARI-USD ${ANARI_USD_BRANCH} is ${got}," \
             "expected ${ANARI_USD_COMMIT}" >&2; exit 1; }

# OpenUSD and the ANARI SDK both come from the stages above, so the device is
# compiled against exactly the libraries the final image ships.
RUN cmake -S /src/anari-usd -B /build -G Ninja \
      -DCMAKE_BUILD_TYPE=Release \
      -DCMAKE_INSTALL_PREFIX=/usr/local \
      -DANARI_ROOT_DIR=/usr/local \
      -DCMAKE_PREFIX_PATH="/opt/usd;/usr/local" \
      -DUSD_DEVICE_BUILD_VERSION_EXPLICIT=1 \
      -DUSD_DEVICE_BUILD_EXAMPLES=OFF \
      -DUSD_DEVICE_MPI_ENABLED=OFF \
 && cmake --build /build -j "${JOBS}" \
 && cmake --install /build \
 && rm -rf /build /src/anari-usd

# ==== Stage 6: the nine ANARI examples ====================================
FROM anari-build AS examples-build

ARG JOBS=8

COPY vendor/ /src/vendor/

RUN cmake -S /src/vendor -B /build -G Ninja \
      -DCMAKE_BUILD_TYPE=Release \
      -DCMAKE_INSTALL_PREFIX=/usr/local \
      -DCMAKE_PREFIX_PATH=/usr/local \
 && cmake --build /build -j "${JOBS}" \
 && cmake --install /build \
 && rm -rf /build /src/vendor

# ==== Stage 7: the five streaming presets =================================
FROM sys AS presets

COPY vendor/presets/make_presets.py /src/make_presets.py
# pathlines is vendored data: its generator was not kept with the others.
COPY vendor/presets/pathlines /opt/jusync/presets/pathlines

RUN python3 /src/make_presets.py --out /opt/jusync/presets \
 && rm -f /src/make_presets.py \
 && for p in fast-morph large-cloud mesh pathlines streamlines; do \
        test -f "/opt/jusync/presets/$p/preset.meta" || { echo "missing preset $p" >&2; exit 1; }; \
    done \
 && du -sh /opt/jusync/presets

# ==== Stage 8: ParaView 6.2 against the patched VTK =======================
FROM anari-build AS pv-build

ARG PV_VERSION=v6.2.0
ARG VTK_COMMIT=a970ec452229b1a0953684c00ecd9fe612778b8a
ARG APPLY_VTK_PATCH=1
ARG JOBS=8
ARG PV_USE_PYTHON=OFF
ARG PROBE_CONFIGURE_ONLY=0

COPY patches/ /patches/

# QtTesting must exist even with testing off: CMake declares Paraview::qttesting
# unconditionally when Qt is on. Fail loudly if the VTK pin moves, so the
# patches cannot silently stop describing reality.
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

# libpvtime: answers the ANARI mapper node's DATA_TIME_STEP lookup with
# ParaView's animation time.
COPY docker/pvtime.cpp /src/pvtime.cpp
RUN g++ -O2 -shared -fPIC -o /opt/pv62/lib/libpvtime.so /src/pvtime.cpp -ldl \
 && test -f /opt/pv62/lib/libpvtime.so

# ==== Stage 9: runtime ====================================================
FROM sys

ARG IMAGE_TAG=dev
ARG IMAGE_CREATED=unknown

COPY --from=usd-build     /opt/usd          /opt/usd
COPY --from=anari-build   /usr/local/lib    /usr/local/lib
COPY --from=anari-build   /usr/local/include /usr/local/include
COPY --from=device-build  /usr/local/lib/libanari_library_usd.so /usr/local/lib/
COPY --from=device-build  /usr/local/lib/libUsdBridge_Volume.so  /usr/local/lib/
COPY --from=examples-build /usr/local/bin   /usr/local/bin
COPY --from=pv-build      /opt/pv62         /opt/pv62
COPY --from=presets       /opt/jusync/presets /opt/jusync/presets

# Launchers and the desktop session.
COPY docker/scratch/entrypoint.sh            /usr/local/bin/entrypoint.sh
COPY docker/scratch/jusync-xstartup          /usr/local/bin/jusync-xstartup
COPY docker/scratch/jusync-preset            /usr/local/bin/jusync-preset
COPY docker/scratch/jusync-anim-dt           /usr/local/bin/jusync-anim-dt
COPY docker/scratch/jusync-frame-index       /usr/local/bin/jusync-frame-index
COPY docker/scratch/anari-env.sh             /usr/local/bin/anari-env.sh
COPY docker/scratch/paraview                 /usr/local/bin/paraview
COPY docker/scratch/pvserver                 /usr/local/bin/pvserver
COPY docker/scratch/anari-env.sh             /opt/pv62/anari-env.sh
COPY docker/scratch/start-paraview-anari.sh  /opt/pv62/start-paraview-anari.sh
COPY docker/scratch/jusync-anari.sh          /etc/profile.d/jusync-anari.sh

# Desktop theme, panel, compositor and icons.
COPY docker/scratch/desktop/fluxbox-init     /root/.fluxbox/init
COPY docker/scratch/desktop/fluxbox-menu     /root/.fluxbox/menu
COPY docker/scratch/desktop/tint2rc          /root/.config/tint2/tint2rc
COPY docker/scratch/desktop/picom.conf       /root/.config/picom.conf
COPY docker/scratch/desktop/start-paraview.sh        /root/Desktop/start-paraview.sh
COPY docker/scratch/desktop/start-paraview.desktop   /root/Desktop/start-paraview.desktop
COPY docker/scratch/desktop/jusync-paraview.desktop  /root/Desktop/jusync-paraview.desktop
COPY docker/scratch/desktop/xterm.desktop    /usr/share/applications/xterm.desktop
COPY docker/scratch/desktop/jusync.png       /usr/share/backgrounds/jusync.png
COPY docker/scratch/desktop/paraview.png     /usr/share/icons/hicolor/64x64/apps/paraview.png

# The ANARI module search path points at /usr/local/lib/anari, so mirror the
# device there as well as in /usr/local/lib.
RUN set -eux; \
    mkdir -p /usr/local/lib/anari; \
    ln -sfn ../libanari_library_usd.so \
        /usr/local/lib/anari/libanari_library_usd.so; \
    chmod +x /usr/local/bin/entrypoint.sh /usr/local/bin/jusync-xstartup \
             /usr/local/bin/jusync-preset /usr/local/bin/jusync-anim-dt \
             /usr/local/bin/jusync-frame-index /usr/local/bin/anari-env.sh \
             /usr/local/bin/paraview /usr/local/bin/pvserver \
             /opt/pv62/anari-env.sh /opt/pv62/start-paraview-anari.sh \
             /root/Desktop/start-paraview.sh; \
    for p in fast-morph large-cloud mesh pathlines streamlines; do \
        printf '%s\n' \
          '[Desktop Entry]' \
          'Type=Application' \
          'Version=1.0' \
          "Name=ParaView preset: $p" \
          "Comment=Open the $p sample on the ANARI usd device" \
          "Exec=/usr/local/bin/jusync-preset $p" \
          'Icon=paraview' \
          'Terminal=false' \
          'Categories=Graphics;Science;' \
          > "/usr/share/applications/jusync-preset-$p.desktop"; \
    done; \
    ldconfig

# The desktop starts bare: fluxbox, tint2 and an xterm, with nothing launched
# for you. Set JUSYNC_AUTOSTART_PV=1 to restore the previous behaviour, which
# opened JUSYNC_PRESET as soon as the container came up.
ENV PVDIR=/opt/pv62 \
    LD_LIBRARY_PATH=/opt/usd/lib:/usr/local/lib \
    ANARI_LIBRARY=usd \
    ANARI_LIBRARY_PATH=/usr/local/lib \
    ANARI_MODULE_PATH=/usr/local/lib/anari:/usr/local/lib \
    ANARI_USD_DISABLE_GC=1 \
    DISPLAY=:1 \
    LIBGL_ALWAYS_SOFTWARE=1 \
    JUSYNC_AUTOSTART_PV=0 \
    JUSYNC_PRESET=fast-morph \
    JUSYNC_RAWGEO=1 \
    JUSYNC_RAWGEO_SNAPSHOT_DIR=/work/snaps \
    JUSYNC_VNC_PASSWORD=jusync \
    JUSYNC_VNC_RESOLUTION=1600x900

LABEL org.opencontainers.image.title="paraview_anari_usd" \
      org.opencontainers.image.version="${IMAGE_TAG}" \
      org.opencontainers.image.created="${IMAGE_CREATED}" \
      org.opencontainers.image.description="ParaView 6.2.0 (VTK 9.7.1 + MR !13830 ANARI time-step backport) on the ANARI-USD device built from staticx-g7/ANARI-USD, with the VNC desktop, the five streaming presets and the nine ANARI examples - built from scratch on ubuntu:24.04"

WORKDIR /work
EXPOSE 5555 5556 5901 6080

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
CMD ["sleep", "infinity"]
