#!/usr/bin/env bash

set -Eeuo pipefail

if [[ "${DEBUG:-0}" == "1" ]]; then
  set -x
fi

log() {
  printf '%s [startup] %s\n' "$(date -Iseconds)" "$*"
}

RESOLUTION="${RESOLUTION:-1920x1080}"
DEPTH="${DEPTH:-24}"
PUID="${PUID:-99}"
PGID="${PGID:-100}"
VIDEO_GID="${VIDEO_GID:-44}"
RENDER_GID="${RENDER_GID:-109}"
CONFIG_ROOT="/config"
OBS_CONFIG_DIR="${CONFIG_ROOT}/obs-studio"

for value_name in PUID PGID VIDEO_GID RENDER_GID; do
  value="${!value_name}"
  if [[ ! "${value}" =~ ^[0-9]+$ ]]; then
    log "ERROR: ${value_name} must be a numeric group/user ID; received '${value}'."
    exit 2
  fi
done
if [[ "${PUID}" == "0" || "${PGID}" == "0" ]]; then
  log "ERROR: OBS must run as an unprivileged user; PUID and PGID cannot be 0."
  exit 2
fi

# Allow the container's OBS process to use the host's actual GPU device GIDs.
ensure_group_for_gid() {
  local preferred_name="$1"
  local target_gid="$2"
  local group_name=""
  local preferred_gid=""

  if getent group "${preferred_name}" >/dev/null; then
    preferred_gid="$(getent group "${preferred_name}" | cut -d: -f3)"
    if [[ "${preferred_gid}" == "${target_gid}" ]]; then
      group_name="${preferred_name}"
    fi
  fi

  if [[ -z "${group_name}" ]]; then
    group_name="$(getent group "${target_gid}" | cut -d: -f1 || true)"
  fi

  if [[ -z "${group_name}" ]]; then
    group_name="host-${preferred_name}-${target_gid}"
    groupadd --non-unique --gid "${target_gid}" "${group_name}"
  fi

  usermod -aG "${group_name}" obs
}

# Match the configured appdata owner (Unraid commonly uses 99:100).
CURRENT_PGID="$(getent group obs | cut -d: -f3)"
if [[ "${PGID}" != "${CURRENT_PGID}" ]]; then
  groupmod --non-unique --gid "${PGID}" obs
fi
CURRENT_PUID="$(id -u obs)"
if [[ "${PUID}" != "${CURRENT_PUID}" ]]; then
  usermod --non-unique --uid "${PUID}" obs
fi
usermod --gid obs obs
ensure_group_for_gid video "${VIDEO_GID}"
ensure_group_for_gid render "${RENDER_GID}"

mkdir -p "${CONFIG_ROOT}" "/run/user/${PUID}" /home/obs/.cache
chown -R "${PUID}:${PGID}" "/run/user/${PUID}" /home/obs
chmod 0700 "/run/user/${PUID}"

# The old Compose files mounted the contents of obs-studio directly at the
# host config directory. Move those root-level files into OBS's XDG subfolder
# on first start so existing scenes/profiles are retained after the /config
# mountpoint change.
if [[ ! -d "${OBS_CONFIG_DIR}" ]]; then
  shopt -s dotglob nullglob
  legacy_entries=("${CONFIG_ROOT}"/*)
  shopt -u dotglob nullglob
  if (( ${#legacy_entries[@]} > 0 )); then
    mkdir -p "${OBS_CONFIG_DIR}"
    for entry in "${legacy_entries[@]}"; do
      [[ "${entry}" == "${OBS_CONFIG_DIR}" ]] && continue
      mv -- "${entry}" "${OBS_CONFIG_DIR}/"
    done
    log "Migrated existing OBS configuration into ${OBS_CONFIG_DIR}."
  fi
fi

if [[ "${FIX_CONFIG_PERMISSIONS:-1}" == "1" ]]; then
  chown -R "${PUID}:${PGID}" "${CONFIG_ROOT}"
fi

export HOME=/home/obs
export XDG_CONFIG_HOME="${CONFIG_ROOT}"
export XDG_RUNTIME_DIR="/run/user/${PUID}"
export DISPLAY=:0
export XDG_SESSION_TYPE=x11
export QT_X11_NO_MITSHM=1

# Pass the supplemental GPU groups assigned by Docker through to the
# unprivileged OBS process, while not granting it root's primary group.
OBS_GROUPS="$(
  {
    id -G obs
    id -G root
  } | tr ' ' '\n' | awk '$1 ~ /^[0-9]+$/ && $1 != 0' | sort -nu | paste -sd, -
)"
if [[ -z "${OBS_GROUPS}" ]]; then
  log 'ERROR: Could not determine supplemental groups for OBS.'
  exit 1
fi

run_as_obs() {
  setpriv --reuid="${PUID}" --regid="${PGID}" --groups="${OBS_GROUPS}" -- \
    env HOME="/home/obs" USER=obs LOGNAME=obs \
      XDG_CONFIG_HOME="${CONFIG_ROOT}" \
      XDG_RUNTIME_DIR="/run/user/${PUID}" \
      DISPLAY=:0 XDG_SESSION_TYPE=x11 QT_X11_NO_MITSHM=1 \
      "$@"
}

dump_debug() {
  log 'Diagnostics:'
  log "Container user: $(id)"
  log "OBS user: $(id obs)"
  log '/dev/dri nodes:'
  ls -l /dev/dri 2>/dev/null || true
  log 'NVIDIA runtime:'
  if command -v nvidia-smi >/dev/null 2>&1; then nvidia-smi || true; else log 'nvidia-smi is not exposed in this container.'; fi
  log 'Xorg/Xvfb log:'
  tail -n 100 /tmp/xorg.log 2>/dev/null || true
  if [[ -n "${DISPLAY:-}" ]]; then
    log 'OpenGL renderer:'
    run_as_obs glxinfo -B 2>/dev/null || true
    log 'Xrandr outputs:'
    xrandr 2>/dev/null || true
    if command -v vainfo >/dev/null 2>&1; then
      log 'VA-API information:'
      run_as_obs vainfo 2>/dev/null | head -n 60 || true
    fi
  fi
  log 'Listening ports:'
  netstat -tuln 2>/dev/null || true
  log 'Process tree:'
  ps -eo pid,ppid,user,cmd --forest || true
}

cleanup() {
  local status=$?
  log 'Stopping container services...'
  pkill -TERM -x obs 2>/dev/null || true
  pkill -TERM -x lxqt-session 2>/dev/null || true
  pkill -TERM -x startlxqt 2>/dev/null || true
  pkill -TERM -x x11vnc 2>/dev/null || true
  pkill -TERM -x websockify 2>/dev/null || true
  pkill -TERM -x avahi-daemon 2>/dev/null || true
  if [[ -n "${X_PID:-}" ]] && kill -0 "${X_PID}" 2>/dev/null; then
    kill -TERM "${X_PID}" 2>/dev/null || true
  fi
  return "${status}"
}

err_trap() {
  local status=$?
  log "ERROR: command failed with status ${status}: ${BASH_COMMAND}"
  dump_debug || true
  exit "${status}"
}

trap cleanup EXIT
trap 'exit 0' SIGINT SIGTERM
trap err_trap ERR

# Start system D-Bus first; Avahi uses it for service discovery.
rm -f /run/dbus/pid
mkdir -p /run/dbus
log 'Starting system D-Bus...'
dbus-daemon --system --fork
log 'Starting Avahi/mDNS...'
avahi-daemon --no-drop-root --daemonize

log 'GPU devices visible to the container:'
ls -l /dev/dri 2>/dev/null || true
if command -v nvidia-smi >/dev/null 2>&1; then nvidia-smi || true; fi

start_xorg() {
  log 'Starting Xorg on display :0...'
  Xorg :0 -nolisten tcp -ac -noreset > /tmp/xorg.log 2>&1 &
  X_PID=$!
}

start_xvfb() {
  log "Starting Xvfb fallback on display :0 (${RESOLUTION}x${DEPTH})..."
  Xvfb :0 -screen 0 "${RESOLUTION}x${DEPTH}" -nolisten tcp -ac > /tmp/xorg.log 2>&1 &
  X_PID=$!
}

wait_for_x() {
  local attempt=0
  until DISPLAY=:0 xset q >/dev/null 2>&1; do
    attempt=$((attempt + 1))
    if (( attempt >= 20 )); then
      return 1
    fi
    log "Waiting for X server (${attempt}/20)..."
    sleep 1
  done
}

USE_XVFB=0
start_xorg
sleep 2
if ! wait_for_x; then
  log 'Xorg did not become ready; falling back to Xvfb (hardware acceleration will be unavailable).'
  kill -TERM "${X_PID}" 2>/dev/null || true
  wait "${X_PID}" 2>/dev/null || true
  start_xvfb
  USE_XVFB=1
  if ! wait_for_x; then
    log 'FATAL: neither Xorg nor Xvfb could start.'
    tail -n 100 /tmp/xorg.log || true
    exit 1
  fi
fi

export DISPLAY=:0
if [[ "${USE_XVFB}" == '0' ]]; then
  connected_output="$(xrandr | awk '/ connected/{print $1; exit}')"
  if [[ -n "${connected_output}" ]]; then
    log "Setting display resolution to ${RESOLUTION} on ${connected_output}."
    xrandr --output "${connected_output}" --mode "${RESOLUTION}" || true
  else
    log 'No connected physical output was detected; retaining the Xorg default mode.'
  fi
fi

# Desktop and OBS are launched together under the same unprivileged session bus.
if [[ -n "${VNC_PASSWORD:-}" ]]; then
  x11vnc -storepasswd "${VNC_PASSWORD}" /run/x11vnc.pass >/dev/null 2>&1
  VNC_AUTH=( -rfbauth /run/x11vnc.pass )
else
  log 'WARNING: VNC_PASSWORD is empty; VNC/noVNC access is unauthenticated.'
  VNC_AUTH=( -nopw )
fi

x11vnc -display :0 "${VNC_AUTH[@]}" -forever -shared -rfbport 5900 &
sleep 2
websockify --web=/usr/share/novnc/ 6081 localhost:5900 &
log 'noVNC is available at http://<host>:6081/vnc.html (VNC TCP port 5900).'

if [[ "${USE_XVFB}" == '1' ]]; then
  xmessage -center -timeout 25 'OBS is running with Xvfb fallback. GPU acceleration is unavailable.' &
fi

log 'Starting LXQt desktop and OBS as the unprivileged obs user...'
run_as_obs dbus-run-session -- /bin/bash -c '
  pulseaudio --start --exit-idle-time=-1 >/dev/null 2>&1 || true
  startlxqt &
  LXQT_PID=$!
  obs
  OBS_STATUS=$?
  kill "${LXQT_PID}" 2>/dev/null || true
  wait "${LXQT_PID}" 2>/dev/null || true
  exit "${OBS_STATUS}"
'
