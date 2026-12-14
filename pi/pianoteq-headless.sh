#!/bin/sh
# Picks the Pianoteq prefs (= audio device) by which USB interface is plugged in.
#   Scarlett Solo -> Pianoteq91.prefs           (home, 44.1 kHz)
#   Stage Air V2  -> Pianoteq91-stageair.prefs  (on the road, 48 kHz only)
#   neither       -> Pianoteq91-stream.prefs    (ALSA loopback -> browser stream, 48 kHz)
P=/home/bart/.config/Modartt
PREFS=$P/Pianoteq91-stream.prefs
for i in $(seq 15); do   # USB audio may enumerate after this service starts
  grep -q Scarlett /proc/asound/cards && { PREFS=$P/Pianoteq91.prefs; break; }
  grep -q "Stage Air" /proc/asound/cards && { PREFS=$P/Pianoteq91-stageair.prefs; break; }
  sleep 1
done
echo "Using $PREFS"
exec "/home/bart/pianoteq/Pianoteq 9" --headless --serve 0.0.0.0:8081 --prefs "$PREFS"
