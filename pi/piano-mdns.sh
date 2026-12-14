#!/bin/sh
# Announces piano.local (mDNS alias next to retropie.local) for the current IPv4 address.
# Re-announces when the IP changes (other network) or avahi-publish dies (avahi restart).
# ponytail: one IP only (first global IPv4); fine while the Pi is on one network at a time.
while :; do
  ip=$(ip -4 -o addr show scope global | awk '{print $4}' | cut -d/ -f1 | head -1)
  if [ "$ip" != "$cur" ] || { [ -n "$pid" ] && ! kill -0 "$pid" 2>/dev/null; }; then
    [ -n "$pid" ] && kill "$pid" 2>/dev/null
    cur=$ip pid=
    if [ -n "$ip" ]; then
      avahi-publish -a -R piano.local "$ip" & pid=$!
    fi
  fi
  sleep 10
done
