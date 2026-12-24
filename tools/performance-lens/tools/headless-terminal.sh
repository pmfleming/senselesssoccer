#!/usr/bin/env bash
# Runs a command in a real Ghostty window that nobody sees: on a compositor
# without a screen, apart from the user's session, settings and desktop bus.
#   nix develop .#terminal --command tools/headless-terminal.sh COMMAND ARGS...
# Drawing really happens, on the processor's graphics unit, but nothing is
# shown, so presenting a frame costs less than on a desktop.
set -u
command -v cage >/dev/null && command -v ghostty >/dev/null || { echo "needs cage and ghostty: use nix develop .#terminal" >&2; exit 127; }
home=$(mktemp -d "${TMPDIR:-/tmp}/oplens-terminal.XXXXXX")
trap 'rm -rf "$home"' EXIT
trap 'kill $child 2>/dev/null; wait $child' TERM INT
unset DISPLAY WAYLAND_DISPLAY HYPRLAND_INSTANCE_SIGNATURE
export DBUS_SESSION_BUS_ADDRESS=disabled:
export XDG_RUNTIME_DIR=$home XDG_CONFIG_HOME=$home/config XDG_CACHE_HOME=$home/cache XDG_STATE_HOME=$home/state XDG_DATA_HOME=$home/data
export WLR_BACKENDS=headless WLR_LIBINPUT_NO_DEVICES=1
cage -- ghostty --config-default-files=false --gtk-single-instance=false \
	--window-decoration=none --confirm-close-surface=false --font-size="${OPLENS_FONT_SIZE:-9}" -e "$@" &
child=$!
wait $child
