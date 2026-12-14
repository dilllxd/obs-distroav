# syntax=docker/dockerfile:1.7
FROM ubuntu:24.04

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

ENV DEBIAN_FRONTEND=noninteractive \
    XDG_CONFIG_HOME=/config

# Keep common desktop and service dependencies together. BuildKit cache mounts
# retain APT indexes and downloaded packages across builds without putting them
# into the final image layers.
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt/lists,sharing=locked \
    set -eux; \
    rm -f /etc/apt/apt.conf.d/docker-clean; \
    apt-get update; \
    apt-get install -y --no-install-recommends \
      software-properties-common \
      ca-certificates curl gnupg2 lsb-release sudo \
      dbus dbus-x11 avahi-daemon libnss-mdns \
      x11vnc xserver-xorg-core x11-utils x11-xserver-utils x11-apps xvfb \
      lxqt-core lxqt-panel pcmanfm-qt qterminal openbox \
      novnc websockify python3-websockify net-tools procps psmisc util-linux \
      libglib2.0-0 libsm6 libxrender1 libxext6 \
      libgl1 libegl1 libgles2 libglx0 libgbm1 libdrm2 \
      mesa-utils xinit xserver-xorg-input-all \
      ffmpeg pulseaudio pulseaudio-utils alsa-utils \
      fonts-dejavu-core fonts-liberation

# Intel and AMD userspace drivers are independent of the OBS package layer.
# NVIDIA drivers are deliberately supplied by the host NVIDIA Container Toolkit.
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt/lists,sharing=locked \
    set -eux; \
    add-apt-repository -y ppa:kobuk-team/intel-graphics; \
    apt-get update; \
    apt-get install -y --no-install-recommends \
      libze-intel-gpu1 libze1 intel-metrics-discovery intel-opencl-icd clinfo intel-gsc \
      intel-media-va-driver-non-free libmfx-gen1 libvpl2 libvpl-tools \
      libva2 libva-glx2 libva-drm2 libva-x11-2 va-driver-all vainfo \
      libdrm-amdgpu1 libvulkan1 mesa-vulkan-drivers mesa-va-drivers libgl1-mesa-dri; \
    ldconfig

# Keep OBS repository setup and version validation separate from graphics libs.
# Change OBS_MIN_VERSION here without invalidating the common or GPU layers.
ARG OBS_MIN_VERSION=32.0
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt/lists,sharing=locked \
    set -eux; \
    add-apt-repository -y ppa:obsproject/obs-studio; \
    apt-get update; \
    apt-get install -y --no-install-recommends obs-studio; \
    OBS_VERSION="$(dpkg-query -W -f='${Version}' obs-studio)"; \
    echo "OBS Studio package version: ${OBS_VERSION}"; \
    if ! dpkg --compare-versions "${OBS_VERSION}" ge "${OBS_MIN_VERSION}"; then \
      echo "ERROR: OBS ${OBS_MIN_VERSION}+ is required; apt selected ${OBS_VERSION}." >&2; \
      exit 1; \
    fi

# Pin the helper to the DistroAV 6.2.2 source commit instead of mutable master.
ARG NDI_INSTALLER_HELPER_REF=9b1635f
RUN set -eux; \
    curl -fsSL "https://raw.githubusercontent.com/DistroAV/DistroAV/${NDI_INSTALLER_HELPER_REF}/CI/libndi-get.sh" -o /tmp/libndi-get.sh; \
    chmod 0755 /tmp/libndi-get.sh; \
    /tmp/libndi-get.sh install; \
    ldconfig; \
    test -e /usr/local/lib/libndi.so.6; \
    test -e /usr/local/lib/libndi.so.5; \
    ldconfig -p | grep -q 'libndi.so.6'; \
    rm -f /tmp/libndi-get.sh

# DistroAV is its own cacheable unit. Bumping this version only rebuilds this
# plugin layer and the layers after it; its package checksum remains pinned.
ARG DISTROAV_VERSION=6.2.2
ARG DISTROAV_SHA256=d953385aa3082612899111801a05f63970163737cf3ab71128f56c58917bb826
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt/lists,sharing=locked \
    set -eux; \
    curl -fsSL "https://github.com/DistroAV/DistroAV/releases/download/${DISTROAV_VERSION}/distroav-${DISTROAV_VERSION}-x86_64-linux-gnu.deb" -o /tmp/distroav.deb; \
    echo "${DISTROAV_SHA256}  /tmp/distroav.deb" | sha256sum -c -; \
    apt-get update; \
    apt-get install -y --no-install-recommends /tmp/distroav.deb; \
    DISTROAV_PLUGIN="$(find /usr/lib -path '*/obs-plugins/*.so' \( -iname '*distroav*.so' -o -iname '*ndi*.so' \) -print -quit)"; \
    test -n "${DISTROAV_PLUGIN}"; \
    if ldd "${DISTROAV_PLUGIN}" | grep -q 'not found'; then \
      echo 'ERROR: DistroAV has unresolved shared-library dependencies.' >&2; \
      ldd "${DISTROAV_PLUGIN}"; \
      exit 1; \
    fi; \
    rm -f /tmp/distroav.deb

# Aitum is another independently cacheable plugin layer.
ARG AITUM_VERSION=1.2.6
ARG AITUM_SHA256=39f54d68f6812dec8625f47b8239f0c70def1fe7ebeef237086d8e7d09ede3c2
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt/lists,sharing=locked \
