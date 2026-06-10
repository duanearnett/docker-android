#!/bin/bash

set -e

# Writes a log with a key and a value
# as a JSON object on the standard output.
function write_log() {
  echo "{ \"type\": \"$1\", \"value\": \"$2\" }"
}

# Writes a state update on the standard output.
function update_state() {
  write_log "state-update" "$1"
}

function disable_animation() {
  adb shell "settings put global window_animation_scale 0.0"
  adb shell "settings put global transition_animation_scale 0.0"
  adb shell "settings put global animator_duration_scale 0.0"
  echo "...Disable animations"
};

function hidden_policy() {
  adb shell "settings put global hidden_api_policy_pre_p_apps 1;settings put global hidden_api_policy_p_apps 1;settings put global hidden_api_policy 1"
  echo "...Hidden policy"
};

# Moves SurfaceFlinger composition and HWUI app rendering off the software
# GLES translator (llvmpipe) onto Vulkan (skiavk), which routes guest-Vulkan
# -> host-Vulkan -> the real GPU. Without this the CPU-bound compositor causes
# severe jank/ANRs even on idle views. Done post-boot because the emulator's
# -prop only accepts qemu.* properties, not debug.*; restarting SurfaceFlinger
# needs root (ctl.restart is blocked from the adb shell domain).
function force_vulkan_renderer() {
  adb root >/dev/null 2>&1 || true
  adb wait-for-device
  adb shell setprop debug.renderengine.backend skiavk
  adb shell setprop debug.hwui.renderer skiavk
  adb shell setprop ctl.restart surfaceflinger
  echo "...Force Vulkan RenderEngine (skiavk)"
};


# Waits for the emulator to boot and writes
# state updates on the standard output.
function wait_for_boot() {
  update_state "ANDROID_BOOTING"

  # Waiting for the ADB server to start.
  adb wait-for-device

  # Waiting for the boot sequence to be completed.
  TIMEOUT=300
  COUNTER=0
  COMPLETED=$(adb shell getprop sys.boot_completed | tr -d '\r')
  while [ "$COMPLETED" != "1" ]; do
    if [ $COUNTER -ge $TIMEOUT ]; then
      echo "Error: Emulator failed to boot within $TIMEOUT seconds."
      exit 1
    fi
    COMPLETED=$(adb shell getprop sys.boot_completed | tr -d '\r')
    sleep 5
    COUNTER=$((COUNTER + 5))
  done
  sleep 1
  if [ "$DISABLE_ANIMATION" = "true" ]; then
  disable_animation
  sleep 1
  fi

  if [ "$DISABLE_HIDDEN_POLICY" = "true" ]; then
  hidden_policy
  sleep 1
  fi

  if [ "$FORCE_VULKAN_RENDERER" = "true" ]; then
  force_vulkan_renderer
  sleep 3
  fi
  update_state "ANDROID_READY"
}
