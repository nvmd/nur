# shellcheck shell=bash
#
# Prepares the Bluetooth controller for the PAN's pairing agent. Runs before
# the agent registers with bluetoothd: the registration makes the adapter
# bondable, so the settings made here hold from the first pairing on.
#
# 1. wait until bluetoothd has published the adapter on D-Bus
# 2. power the controller on, or with --leave-off, leave a controller that is
#    off off (powerOnBoot = false)
# 3. make sure Secure Simple Pairing (SSP) is on: just-works pairing uses it
#
# usage: bluetooth-pan-adapter-prepare <adapter> [--leave-off]
# <adapter> is the controller, e.g. hci0

# for a failing command inside $(...) to end the script too
shopt -s inherit_errexit

adapter=$1
leave_off=no
if [ "${2:-}" = --leave-off ]; then
  leave_off=yes
fi
adapter_path=/org/bluez/$adapter
wanted_ssp=on

# --- adapter state through bluetoothd's D-Bus API

get_adapter_property() {
  busctl --system get-property org.bluez "$adapter_path" org.bluez.Adapter1 "$1"
}

is_published() {
  # using the Powered property because it's always there, when the adapter
  # is published. we don't care about the actual property value
  get_adapter_property Powered >/dev/null 2>&1
}

is_powered() {
  [ "$(get_adapter_property Powered)" = "b true" ]
}

# bluetoothd answers a Powered change when the controller has done it. It
# sends its commands to the controller one at a time, so a Powered change
# completes after the initialization commands bluetoothd has queued, SSP on
# among them. A change that bluetoothd refuses while it is busy is retried
set_powered() {
  local attempt
  for ((attempt = 1; attempt <= 10; attempt++)); do
    if busctl --system set-property org.bluez "$adapter_path" org.bluez.Adapter1 Powered b "$1"; then
      return 0
    fi
    sleep 1
  done
  echo "$adapter: setting Powered to $1 failed 10 times" >&2
  return 1
}

# --- SSP through the kernel's management interface: bluetoothd has no D-Bus
# property for it

ssp_state() {
  local settings
  settings=$(btmgmt --index "$adapter" info | grep 'current settings:')
  case " $settings " in
    *" ssp "*) echo on ;;
    *) echo off ;;
  esac
}

set_ssp() {
  btmgmt --index "$adapter" ssp "$1"
}

check_ssp() {
  local state
  state=$(ssp_state)
  if [ "$state" != "$wanted_ssp" ]; then
    echo "$adapter: Secure Simple Pairing is $state, expected $wanted_ssp" >&2
    exit 1
  fi
}

# --- main

# 1. bluetoothd publishes the adapter after it has read the controller's
# state, some time after bluetooth.service has started. The unit's start
# timeout ends the wait
until is_published; do
  sleep 1
done

# 2. with --leave-off, a controller that is off stays off. It takes the SSP
# setting when it is powered on
if [ "$leave_off" = yes ] && ! is_powered; then
  set_ssp "$wanted_ssp"
  check_ssp
  exit 0
fi

# when the controller is off, bluetoothd's initialization ends with
# powering it on (AutoEnable), or this change follows it
set_powered true

# 3. the controller takes a changed SSP setting when it is powered on again
if [ "$(ssp_state)" != "$wanted_ssp" ]; then
  set_powered false
  set_ssp "$wanted_ssp"
  set_powered true
fi
check_ssp
