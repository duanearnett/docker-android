#!/bin/bash

set -e

source ./emulator-monitoring.sh

# The emulator console port.
EMULATOR_CONSOLE_PORT=5554
# The ADB port used to connect to ADB.
ADB_PORT=5555
OPT_MEMORY=${MEMORY:-8192}
OPT_CORES=${CORES:-4}
OPT_SKIP_AUTH=${SKIP_AUTH:-true}
AUTH_FLAG=
# Start ADB server by listening on all interfaces.
echo "Starting the ADB server ..."
adb -a -P 5037 server nodaemon &

# Detect ip and forward ADB ports from the container's network
# interface to localhost.
LOCAL_IP=$(ip addr list eth0 | grep "inet " | cut -d' ' -f6 | cut -d/ -f1)
socat tcp-listen:"$EMULATOR_CONSOLE_PORT",bind="$LOCAL_IP",fork tcp:127.0.0.1:"$EMULATOR_CONSOLE_PORT" &
socat tcp-listen:"$ADB_PORT",bind="$LOCAL_IP",fork tcp:127.0.0.1:"$ADB_PORT" &

export USER=root

# Creating the Android Virtual Emulator.
TEST_AVD=$(avdmanager list avd | grep -c "android.avd" || true)
if [ "$TEST_AVD" == "1" ]; then
  echo "Use the exists Android Virtual Emulator ..."
else
  echo "Creating the Android Virtual Emulator ..."
  echo "Using package '$PACKAGE_PATH', ABI '$ABI' and device '$DEVICE_ID' for creating the emulator"
  echo no | avdmanager create avd \
    --force \
    --name android \
    --abi "$ABI" \
    --package "$PACKAGE_PATH" \
    --device "$DEVICE_ID"
fi

# Removes stale AVD lock files left behind by a previous emulator instance
# that exited uncleanly (e.g. the container was force-killed), or by an
# earlier GPU-mode attempt in the fallback chain below. Without this, the
# emulator aborts with "Running multiple emulators with the same AVD ...".
# Safe because no emulator owns the AVD at call time.
function clean_avd_locks() {
  local avd_dir="${ANDROID_AVD_HOME:-/data}/android.avd"
  if [ -d "$avd_dir" ]; then
    local locks
    locks=$(find "$avd_dir" -maxdepth 1 -name '*.lock')
    if [ -n "$locks" ]; then
      echo "Removing stale AVD lock files ..."
      echo "$locks" | xargs rm -f
    fi
  fi
}

if [ "$OPT_SKIP_AUTH" == "true" ]; then
  AUTH_FLAG="-skip-adb-auth"
fi

# Build the common emulator flags shared across every GPU mode.
EMULATOR_FLAGS=(
  -avd android
  -memory "$OPT_MEMORY"
  -no-boot-anim
  -cores "$OPT_CORES"
  -ranchu
  -no-window
  -no-snapshot
)
if [ -n "$AUTH_FLAG" ]; then
  EMULATOR_FLAGS+=("$AUTH_FLAG")
fi
if [ -n "$EXTRA_FLAGS" ]; then
  # Intentionally unquoted: allow multiple space-separated extra flags.
  EMULATOR_FLAGS+=($EXTRA_FLAGS)
fi

# Launches the emulator (foreground/blocking) with the given GPU mode.
# Clears any stale AVD lock first so a previous failed attempt in the
# fallback chain can't block this one. Returns the emulator's exit code.
function launch_emulator() {
  local gpu_mode="$1"
  clean_avd_locks
  echo "Starting the emulator ..."
  echo "OPTIONS:"
  echo "SKIP ADB AUTH - $OPT_SKIP_AUTH"
  echo "GPU           - $gpu_mode"
  echo "MEMORY        - $OPT_MEMORY"
  echo "CORES         - $OPT_CORES"
  emulator -gpu "$gpu_mode" "${EMULATOR_FLAGS[@]}"
}

# Asynchronously write boot-state updates on the standard output. Started
# once: whichever GPU mode below boots successfully will satisfy it.
wait_for_boot &

if [ -n "$EMULATOR_GPU_MODE" ]; then
  # Hardware-accelerated, headless rendering: drive the host GPU directly
  # through its DRI render node with a surfaceless EGL context -- no X
  # server. Used by the AMD service (EMULATOR_GPU_MODE=host).
  unset DISPLAY
  export EGL_PLATFORM=surfaceless
  # The emulator bundles its own Vulkan loader that ignores Mesa's
  # device-select layer, so it enumerates the software 'llvmpipe' device and
  # ANGLE picks it (CPU rendering). Restrict the loader to the RADV ICD when
  # present so the real GPU is the only Vulkan device. (Debian/Ubuntu Mesa
  # names it radeon_icd.json -- note: no .x86_64 suffix.)
  RADV_ICD=/usr/share/vulkan/icd.d/radeon_icd.json
  if [ -f "$RADV_ICD" ]; then
    export VK_ICD_FILENAMES="$RADV_ICD"
    export VK_DRIVER_FILES="$RADV_ICD"
  fi

  # Try the requested mode, then software as a last resort so the container
  # always boots. `host` gets an ANGLE step in between, since host's
  # GLES/EGL path fails headless (no X / EGL display).
  case "$EMULATOR_GPU_MODE" in
    host) GPU_MODES=(host angle_indirect swiftshader_indirect) ;;
    *)    GPU_MODES=("$EMULATOR_GPU_MODE" swiftshader_indirect) ;;
  esac
  for mode in "${GPU_MODES[@]}"; do
    echo "Attempting GPU mode: $mode"
    if launch_emulator "$mode"; then
      break
    fi
    echo "Emulator exited non-zero with GPU mode '$mode'; trying next fallback ..."
  done
  update_state "ANDROID_STOPPED"
else
  # Legacy behavior, unchanged: the NVIDIA host path uses an Xvfb
  # framebuffer; everything else renders in software.
  if [ "$GPU_ACCELERATED" == "true" ]; then
    export DISPLAY=":0.0"
    export GPU_MODE="host"
    Xvfb "$DISPLAY" -screen 0 1920x1080x16 -nolisten tcp &
  else
    export GPU_MODE="swiftshader_indirect"
  fi
  launch_emulator "$GPU_MODE" || update_state "ANDROID_STOPPED"
fi


  # -qemu \
  # -smp 8,sockets=1,cores=4,threads=2,maxcpus=8
