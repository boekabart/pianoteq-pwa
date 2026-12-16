#!/bin/sh
# Picks the Pianoteq prefs (= audio device) by which USB interface is plugged in.
#   Scarlett Solo -> Pianoteq91.prefs           (home, 44.1 kHz)
#   Stage Air V2  -> Pianoteq91-stageair.prefs  (on the road, 48 kHz only)
# Waits as long as it takes: USB audio can enumerate late (the udev rule restarts us on plug-in anyway).
# (Browser stream via Pianoteq91-stream.prefs is switched off for now; see docs/RASPBERRY-PI.md.)
P=/home/bart/.config/Modartt
while :; do
  grep -q Scarlett /proc/asound/cards && { PREFS=$P/Pianoteq91.prefs; break; }
  grep -q "Stage Air" /proc/asound/cards && { PREFS=$P/Pianoteq91-stageair.prefs; break; }
  sleep 1
done
echo "Using $PREFS"
exec "/home/bart/pianoteq/Pianoteq 9" --headless --serve 0.0.0.0:8081 --prefs "$PREFS"
