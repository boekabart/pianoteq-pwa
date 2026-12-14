#!/bin/sh
# Idempotent provisioning of the Pianoteq Pi. Run by deploy-pi.ps1 as user bart (uses sudo).
# Restarts Pianoteq only when its service/start script changed, so a redeploy doesn't cut the sound.
set -e
D=$(dirname "$0")
changed=

install_if_changed() { # src dst mode
  cmp -s "$1" "$2" || { install -D -m "$3" "$1" "$2"; changed=1; echo "updated $2"; }
}
install_if_changed "$D/pianoteq-headless.sh" "$HOME/bin/pianoteq-headless.sh" 755
install_if_changed "$D/pianoteq.service" "$HOME/.config/systemd/user/pianoteq.service" 644
pianoteq_changed=$changed changed=
install_if_changed "$D/piano-mdns.sh" "$HOME/bin/piano-mdns.sh" 755
install_if_changed "$D/piano-mdns.service" "$HOME/.config/systemd/user/piano-mdns.service" 644
mdns_changed=$changed

# System files (root): Stage Air volume buttons via triggerhappy
th_changed=
root_install() { # src dst
  cmp -s "$1" "$2" || { sudo install -D -m 644 "$1" "$2"; th_changed=1; echo "updated $2"; }
}
root_install "$D/triggerhappy-volume.conf" /etc/triggerhappy/triggers.d/stageair-volume.conf
root_install "$D/triggerhappy-override.conf" /etc/systemd/system/triggerhappy.service.d/override.conf
if [ -n "$th_changed" ]; then sudo systemctl daemon-reload; sudo systemctl restart triggerhappy; echo "restarted triggerhappy"; fi

# Stage Air V2 prefs: copy of the home prefs, only the audio device and rate (48 kHz only) differ.
# ponytail: made once; delete the file to regenerate it from the current home prefs.
P=$HOME/.config/Modartt
if [ -f "$P/Pianoteq91.prefs" ] && [ ! -f "$P/Pianoteq91-stageair.prefs" ]; then
  sed -e '/name="audio-setup"/,/<\/VALUE>/{s/Scarlett Solo 4th Gen, USB Audio/Creative Stage Air V2, USB Audio/;s/audioDeviceRate="44100.0"/audioDeviceRate="48000.0"/}' \
    "$P/Pianoteq91.prefs" > "$P/Pianoteq91-stageair.prefs"
  echo "created $P/Pianoteq91-stageair.prefs"
fi

command -v avahi-publish >/dev/null || sudo apt-get install -y avahi-utils

sudo loginctl enable-linger "$USER"
systemctl --user daemon-reload
systemctl --user enable --quiet pianoteq piano-mdns
if [ -n "$pianoteq_changed" ]; then systemctl --user restart pianoteq; echo "restarted pianoteq"; fi
if [ -n "$mdns_changed" ]; then systemctl --user restart piano-mdns; echo "restarted piano-mdns"; fi

if ! command -v docker >/dev/null; then
  sudo apt-get update && sudo apt-get install -y docker.io
fi
