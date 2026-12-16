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
mdns_changed=$changed changed=
install_if_changed "$D/pianoteq-stream.py" "$HOME/bin/pianoteq-stream.py" 755
install_if_changed "$D/pianoteq-stream.service" "$HOME/.config/systemd/user/pianoteq-stream.service" 644
stream_changed=$changed

# System files (root): Stage Air volume buttons via triggerhappy
th_changed=
root_install() { # src dst
  cmp -s "$1" "$2" || { sudo install -D -m 644 "$1" "$2"; th_changed=1; echo "updated $2"; }
}
root_install "$D/triggerhappy-volume.conf" /etc/triggerhappy/triggers.d/stageair-volume.conf
root_install "$D/triggerhappy-override.conf" /etc/systemd/system/triggerhappy.service.d/override.conf
if [ -n "$th_changed" ]; then sudo systemctl daemon-reload; sudo systemctl restart triggerhappy; echo "restarted triggerhappy"; fi

# ALSA loopback card for the browser stream: Pianoteq plays to hw:Loopback,0, the streamer captures hw:Loopback,1
th_changed=
root_install "$D/snd-aloop-modprobe.conf" /etc/modprobe.d/snd-aloop.conf
root_install "$D/snd-aloop-modules.conf" /etc/modules-load.d/snd-aloop.conf
grep -q Loopback /proc/asound/cards || sudo modprobe snd-aloop

# Wi-Fi power save off (all networks; persistent via NetworkManager, immediate via iw)
command -v iw >/dev/null || sudo apt-get install -y iw
root_install "$D/wifi-powersave-off.conf" /etc/NetworkManager/conf.d/wifi-powersave-off.conf
sudo iw dev wlan0 set power_save off 2>/dev/null || true

# USB audio that shows up after the start script gave up (slow enumeration) restarts Pianoteq
th_changed=
root_install "$D/pianoteq-usb-audio.rules" /etc/udev/rules.d/90-pianoteq-usb-audio.rules
[ -n "$th_changed" ] && sudo udevadm control --reload

# Stage Air V2 prefs: copy of the home prefs, only the audio device and rate (48 kHz only) differ.
# ponytail: made once; delete the file to regenerate it from the current home prefs.
P=$HOME/.config/Modartt
if [ -f "$P/Pianoteq91.prefs" ] && [ ! -f "$P/Pianoteq91-stageair.prefs" ]; then
  sed -e '/name="audio-setup"/,/<\/VALUE>/{s/Scarlett Solo 4th Gen, USB Audio/Creative Stage Air V2, USB Audio/;s/audioDeviceRate="44100.0"/audioDeviceRate="48000.0"/}' \
    "$P/Pianoteq91.prefs" > "$P/Pianoteq91-stageair.prefs"
  echo "created $P/Pianoteq91-stageair.prefs"
fi
# Stream prefs: same, but to the loopback at 48 kHz / 256 frames (128 underruns against the 4 ms aloop ticks).
if [ -f "$P/Pianoteq91.prefs" ] && [ ! -f "$P/Pianoteq91-stream.prefs" ]; then
  sed -e '/name="audio-setup"/,/<\/VALUE>/{s/Scarlett Solo 4th Gen, USB Audio; Direct hardware device without any conversions/Loopback, Loopback PCM; Direct hardware device without any conversions (1)/;s/audioDeviceRate="44100.0"/audioDeviceRate="48000.0"/}' \
    "$P/Pianoteq91.prefs" > "$P/Pianoteq91-stream.prefs"
  echo "created $P/Pianoteq91-stream.prefs"
fi

command -v avahi-publish >/dev/null || sudo apt-get install -y avahi-utils
python3 -c "import websockets" 2>/dev/null || sudo apt-get install -y python3-websockets

sudo loginctl enable-linger "$USER"
systemctl --user daemon-reload
systemctl --user enable --quiet pianoteq piano-mdns pianoteq-stream
if [ -n "$pianoteq_changed" ]; then systemctl --user restart pianoteq; echo "restarted pianoteq"; fi
if [ -n "$mdns_changed" ]; then systemctl --user restart piano-mdns; echo "restarted piano-mdns"; fi
if [ -n "$stream_changed" ]; then systemctl --user restart pianoteq-stream; echo "restarted pianoteq-stream"; fi

if ! command -v docker >/dev/null; then
  sudo apt-get update && sudo apt-get install -y docker.io
fi
