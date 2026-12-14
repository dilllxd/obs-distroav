FROM ubuntu:24.04

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

ENV DEBIAN_FRONTEND=noninteractive \
    XDG_CONFIG_HOME=/config

# OBS 32+ is required by the requested Aitum Stream Suite setup.
ARG OBS_MIN_VERSION=32.0
ARG DISTROAV_VERSION=6.2.2
ARG DISTROAV_SHA256=d953385aa3082612899111801a05f63970163737cf3ab71128f56c58917bb826
ARG AITUM_VERSION=1.2.6
ARG AITUM_SHA256=39f54d68f6812dec8625f47b8239f0c70def1fe7ebeef237086d8e7d09ede3c2

# This is a single multi-GPU image. Intel and AMD userspace drivers are installed
# together; NVIDIA's proprietary driver libraries are injected by the host's
# NVIDIA Container Toolkit at runtime.
RUN set -eux; \
    test "$(dpkg --print-architecture)" = "amd64"; \
    apt-get update; \
    apt-get install -y --no-install-recommends \
      software-properties-common \
      ca-certificates curl wget gnupg2 lsb-release sudo \
      dbus dbus-x11 avahi-daemon libnss-mdns \
      x11vnc xserver-xorg-core x11-utils x11-xserver-utils x11-apps xvfb \
      lxqt-core lxqt-panel pcmanfm-qt qterminal openbox \
      novnc websockify python3-websockify net-tools procps psmisc util-linux \
      libglib2.0-0 libsm6 libxrender1 libxext6 \
      libgl1 libegl1 libgles2 libglx0 libgbm1 libdrm2 \
      mesa-utils xinit xserver-xorg-input-all \
      ffmpeg pulseaudio pulseaudio-utils alsa-utils \
      fonts-dejavu-core fonts-liberation; \
    add-apt-repository -y ppa:kobuk-team/intel-graphics; \
    add-apt-repository -y ppa:obsproject/obs-studio; \
    apt-get update; \
    apt-get install -y --no-install-recommends \
      obs-studio \
      libze-intel-gpu1 libze1 intel-metrics-discovery intel-opencl-icd clinfo intel-gsc \
      intel-media-va-driver-non-free libmfx-gen1 libvpl2 libvpl-tools \
      libva2 libva-glx2 libva-drm2 libva-x11-2 va-driver-all vainfo \
      libdrm-amdgpu1 libvulkan1 mesa-vulkan-drivers mesa-va-drivers libgl1-mesa-dri; \
    OBS_VERSION="$(dpkg-query -W -f='${Version}' obs-studio)"; \
    echo "OBS Studio package version: ${OBS_VERSION}"; \
    if ! dpkg --compare-versions "${OBS_VERSION}" ge "${OBS_MIN_VERSION}"; then \
      echo "ERROR: OBS ${OBS_MIN_VERSION}+ is required; apt selected ${OBS_VERSION}." >&2; \
      exit 1; \
    fi; \
    rm -rf /var/lib/apt/lists/*

# NDI 6 Runtime. DistroAV's upstream helper downloads and installs
# Install_NDI_SDK_v6_Linux.tar.gz, copies libndi into /usr/local/lib,
# creates the libndi.so.5 compatibility symlink, and runs ldconfig.
RUN set -eux; \
    curl -fsSL https://raw.githubusercontent.com/DistroAV/DistroAV/master/CI/libndi-get.sh -o /tmp/libndi-get.sh; \
    chmod +x /tmp/libndi-get.sh; \
    /tmp/libndi-get.sh install; \
    ldconfig; \
    test -e /usr/local/lib/libndi.so.6; \
    test -e /usr/local/lib/libndi.so.5; \
    ldconfig -p | grep -q 'libndi.so.6'; \
    rm -f /tmp/libndi-get.sh

# DistroAV Linux amd64 package, pinned and checksum-verified.
RUN set -eux; \
    curl -fsSL "https://github.com/DistroAV/DistroAV/releases/download/${DISTROAV_VERSION}/distroav-${DISTROAV_VERSION}-x86_64-linux-gnu.deb" -o /tmp/distroav.deb; \
    echo "${DISTROAV_SHA256}  /tmp/distroav.deb" | sha256sum -c -; \
    apt-get update; \
    apt-get install -y --no-install-recommends /tmp/distroav.deb; \
    rm -f /tmp/distroav.deb; \
    rm -rf /var/lib/apt/lists/*

# Aitum Stream Suite Linux amd64 package. This checksum matches the package
# supplied for this build and the official Aitum 1.2.6 GitHub release asset.
RUN set -eux; \
    curl -fsSL "https://github.com/Aitum/obs-aitum-stream-suite/releases/download/${AITUM_VERSION}/aitum-stream-suite-linux-gnu.deb" -o /tmp/aitum-stream-suite.deb; \
    echo "${AITUM_SHA256}  /tmp/aitum-stream-suite.deb" | sha256sum -c -; \
    test "$(dpkg-deb -f /tmp/aitum-stream-suite.deb Package)" = "aitum-stream-suite"; \
    test "$(dpkg-deb -f /tmp/aitum-stream-suite.deb Version)" = "${AITUM_VERSION}"; \
    test "$(dpkg-deb -f /tmp/aitum-stream-suite.deb Architecture)" = "amd64"; \
    apt-get update; \
    apt-get install -y --no-install-recommends /tmp/aitum-stream-suite.deb; \
    test -f /usr/lib/x86_64-linux-gnu/obs-plugins/aitum-stream-suite.so; \
    if ldd /usr/lib/x86_64-linux-gnu/obs-plugins/aitum-stream-suite.so | grep -q 'not found'; then \
      echo 'ERROR: Aitum Stream Suite has unresolved shared-library dependencies.' >&2; \
      ldd /usr/lib/x86_64-linux-gnu/obs-plugins/aitum-stream-suite.so; \
      exit 1; \
    fi; \
    DISTROAV_PLUGIN="$(find /usr/lib -path '*/obs-plugins/*.so' \( -iname '*distroav*.so' -o -iname '*ndi*.so' \) -print -quit)"; \
    test -n "${DISTROAV_PLUGIN}"; \
    if ldd "${DISTROAV_PLUGIN}" | grep -q 'not found'; then \
      echo 'ERROR: DistroAV has unresolved shared-library dependencies.' >&2; \
      ldd "${DISTROAV_PLUGIN}"; \
      exit 1; \
    fi; \
    rm -f /tmp/aitum-stream-suite.deb; \
    rm -rf /var/lib/apt/lists/*

# The process supervisor stays root to start D-Bus, Avahi, Xorg and VNC.
# OBS and the LXQt desktop run as the unprivileged obs user.
RUN set -eux; \
    getent group video >/dev/null || groupadd --system video; \
    getent group render >/dev/null || groupadd --system render; \
    groupadd --system obs; \
    useradd --uid 1001 --gid obs --create-home --shell /bin/bash obs; \
    usermod -aG video,render obs; \
    install -d -o obs -g obs -m 0755 /config /home/obs/.cache; \
    install -d -o obs -g obs -m 0700 /run/user/1001

COPY start.sh /start.sh
RUN chmod 0755 /start.sh

EXPOSE 5900 6081
VOLUME ["/config"]
WORKDIR /home/obs
ENTRYPOINT ["/start.sh"]
