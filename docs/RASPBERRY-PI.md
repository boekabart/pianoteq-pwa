# Raspberry Pi: the Pianoteq box

How the Pi that runs Pianoteq is set up, how this repo talks to it, and what happens at boot.

## Overview

```
MIDI keyboard (Roland digital piano at home, Roland A-49 on the road) ──USB──┐
                                                                             ▼
                        Raspberry Pi 5 "retropie" — Pianoteq 9 --headless --serve :8081
                                                                             │
             ┌───────────────────────────────┬───────────────────────────────┤ (one of these, chosen at start)
             ▼                               ▼                               ▼
   Focusrite Scarlett Solo          Creative Stage Air V2           (browser stream: off for now)
   (home, 44.1 kHz)                 (road, 48 kHz)                  (see "Browser as speaker")

Browser ──HTTP──► http://piano.local  (nginx in Docker on the Pi, port 80)
                    ├─ /             → PWA (preset browser / remote)
                    ├─ /jsonrpc      → Pianoteq :8081
                    ├─ /audio        → live audio stream (WebSocket, off for now)
                    ├─ /listen.html  → stream receiver
                    └─ /probe.html   → browser audio latency probe
```

- Pianoteq listens to every MIDI input (`listen-all="1"`), so any USB keyboard works without configuration.
- Pianoteq runs without a GUI. You control it through its JSON-RPC server on port 8081. The PWA in this repo is one such client.

## Hardware

| Part | Details |
|---|---|
| Board | Raspberry Pi 5 Model B, 8 GB |
| Audio out | Focusrite Scarlett Solo 4th Gen (USB), or Creative Stage Air V2 (USB), (browser stream switched off for now) |
| MIDI in | Roland Digital Piano (USB, also exposes an audio interface, which isn't used). On the road: Roland A‑49 |
| Network | Wi‑Fi `wlan0` (5 GHz at home), DHCP, normally `192.168.86.30`. Known networks: home and the Starlink hotspot `TheMoon` (`nmcli con show`). No Ethernet connected |
| Names | `retropie.local` (Avahi) and `piano.local` (user service `piano-mdns`, follows IP changes). The bare name `retropie` works only through the home router (`retropie.lan`), and Chrome blocks it |

## OS

- Raspberry Pi OS / Debian 12 (bookworm), aarch64, stock `rpi-2712` kernel (6.12, `PREEMPT`, not RT, `HZ=250`).
- RetroPie is also installed (splash screen, EmulationStation on tty1 via autologin). It has nothing to do with Pianoteq. Hence the hostname.
- No PulseAudio, PipeWire or JACK. Everything uses ALSA directly.
- Real-time limits for the `audio` group (`/etc/security/limits.d/`): `rtprio 95`, `memlock unlimited`, `nice -10`. User `bart` is in `audio`.
- SSH: `ssh retropie` (user `bart`, passwordless sudo).

### Disk writes / pulling the plug

Nothing makes the Pi safe to power off hard:

| What | State |
|---|---|
| Root filesystem | `ext4`, read-write, `noatime` |
| Read-only overlay (raspi-config) | off, now and at next boot |
| log2ram / folder2ram | not installed |
| journald | persistent on the SD card (`/var/log/journal`, ~750 MB) |
| Swap | `dphys-swapfile`, 512 MB |

ext4 journaling usually survives a power cut. A file being written at that moment can still be lost, and Pianoteq writes its prefs when it exits.

Options if this matters:
- **Read-only overlay** (`raspi-config` → Performance → Overlay FS). Fully safe, but every change is lost at reboot: preset choice, favourites and anything `deploy-pi.ps1` installs. Disable it for each deploy.
- **Lighter:** journald `Storage=volatile` and swap off. Far fewer writes, settings stay persistent, but not 100% safe.

## Boot sequence (~16 s until everything runs)

1. **System services:**
   - NetworkManager joins a known Wi‑Fi network, with power save off (`/etc/NetworkManager/conf.d/wifi-powersave-off.conf`).
   - Avahi announces `retropie.local`.
   - triggerhappy runs as `bart` (override in `/etc/systemd/system/triggerhappy.service.d/`) and maps the Stage Air volume buttons.
   - Docker starts container `pianoteq-pwa` (`--restart unless-stopped`): nginx on port 80.
   - The RetroPie splash screen and EmulationStation start too.
2. **User services of `bart`** (linger is enabled, so they start without a login):
   - `pianoteq`: [`pianoteq-headless.sh`](../pi/pianoteq-headless.sh) picks the prefs file by which USB audio interface is present (see the next section), then starts Pianoteq.
   - `piano-mdns`: announces `piano.local`.

With the Scarlett or Stage Air present, Pianoteq starts as soon as the card shows up, so there's no extra delay compared with the old setup. With no USB audio interface the start script keeps waiting (JSON-RPC and the PWA are unavailable until then).

## Pianoteq

| What | Where |
|---|---|
| Binary | `~/pianoteq/Pianoteq 9` (9.1.0, aarch64; installer `~/pianoteq_setup_v910.tar.xz`) |
| Start script | `~/bin/pianoteq-headless.sh` ← [`pi/pianoteq-headless.sh`](../pi/pianoteq-headless.sh) |
| Service | `~/.config/systemd/user/pianoteq.service` ← [`pi/pianoteq.service`](../pi/pianoteq.service) |
| Prefs | `~/.config/Modartt/Pianoteq91*.prefs` (audio device, MIDI, favourites, last preset) |
| Presets / addons / MIDI archive | `~/.local/share/Modartt/Pianoteq/{Presets,Addons,Archive}` |

Pianoteq's audio threads run `SCHED_RR` 65, and its MIDI input thread runs `SCHED_RR` 90. Pianoteq sets this itself, because the `audio` group limits allow it.

### Audio output selection

Pianoteq has only one audio output, stored in its prefs. Pianoteq lists audio devices only when it starts, and the JSON-RPC API can read the device (`getAudioDeviceInfo`) but can't set it. So the start script waits (indefinitely) for a USB interface and passes the matching prefs file with `--prefs`:

| Connected | Prefs | Device / rate / buffer |
|---|---|---|
| Scarlett Solo (wins if more than one is connected) | `Pianoteq91.prefs` | Scarlett, 44.1 kHz, 256 |
| Stage Air V2 | `Pianoteq91-stageair.prefs` | Stage Air, **48 kHz** (the only rate it supports), 256 |
| neither | — | keeps waiting |

- [`setup.sh`](../pi/setup.sh) creates the `-stageair` and `-stream` files once, from the home prefs (with `sed` on the `audio-setup` block). To regenerate one, delete it and deploy again.
- Each prefs file keeps its own favourites and last preset, so they drift apart.
- Plugging in a Stage Air or Scarlett (USB vendor `041e`/`1235`) restarts Pianoteq on its own, through the udev rule `/etc/udev/rules.d/90-pianoteq-usb-audio.rules` ([`pianoteq-usb-audio.rules`](../pi/pianoteq-usb-audio.rules)). That handles re-plugging: unplugging the Stage Air sets Pianoteq to `"status":"stopped"`, and plugging it back in restarts it (tested via USB `authorized` 0/1). It also covers slow enumeration: on the road, with the A-49 on the same bus, the Stage Air once took 27 s and the keyboard 70 s (USB errors -71).
- MIDI keyboards can be unplugged and replugged freely: Pianoteq follows ALSA sequencer announcements and reconnects new ports itself, no restart.
- Which prefs were used: `journalctl --user -u pianoteq -b | grep Using`.
- Backups from before all this: `Pianoteq91.prefs.bak-20261214`, `~/bin/pianoteq-headless.sh.bak-20261214`.

Quick check from any machine:

```sh
curl -s http://piano.local/jsonrpc -H 'Content-Type: application/json' \
  -d '{"jsonrpc":"2.0","method":"getAudioDeviceInfo","params":[],"id":1}'
```

`"status":"running"` means audio is flowing. `"stopped"` usually means the configured device isn't connected.

```sh
systemctl --user status pianoteq piano-mdns
journalctl --user -u pianoteq -f
```

## Remote control (PWA)

- **Pianoteq.Pwa (this repo):** a Blazor WASM app. nginx (Docker image from this repo) serves it and proxies `/jsonrpc` to host `pianoteq` port 8081. Because the app calls its own origin, it needs no CORS settings and no hard-coded IP, and the browser has no mixed-content warnings to raise.
  - **On the Pi:** container `pianoteq-pwa`, port 80, `--add-host pianoteq:host-gateway` → **http://piano.local**. Works on any network the Pi and the client share.
  - **Elsewhere** (`docker-compose up -d` / `deploy.ps1`, port 8080) still works. There `pianoteq` points at `192.168.86.30`.
- **`~/remote-for-pianoteq`** on the Pi: an older third-party remote. Nothing serves it.

## Browser as speaker: live stream (switched off for now)

**Off since 2026-12-16** (not used for now; the Pi should wait for USB audio instead). `setup.sh` disables `pianoteq-stream` and removes `snd-aloop`; the code and `Pianoteq91-stream.prefs` remain. To bring it back, revert the commit "Switch off the browser stream" and redeploy. What follows describes how it worked.

With no USB audio interface connected, Pianoteq plays to the loopback and any browser can be the speaker. Open **http://piano.local/listen.html** and press Start. On iOS this works even in silent mode.

```
Pianoteq ─► hw:Loopback,0 (48 kHz S16, period 256) ─► hw:Loopback,1 ─► arecord (period 128, buffer 1024)
         ─► pianoteq-stream.py :8082 ─► nginx /audio (WebSocket) ─► listen.html
         ─► jitter buffer + drift correction ─► AudioWorklet (https) / ScriptProcessor 256 (http)
```

### Server ([`pi/pianoteq-stream.py`](../pi/pianoteq-stream.py), user service `pianoteq-stream`)
- Wire format: one binary message per 128 frames: `uint32 LE seq`, then S16_LE stereo at 48 kHz. That's 375 messages/s, ~1.5 Mbit/s, with no compression.
- Capture runs all the time, also with no client. Cost: ~0.6% of one core for Python and ~0.1% for `arecord`, ~0.2% of the whole Pi. If no client is connected, nothing is sent.
- Runs `SCHED_FIFO` 60, just below Pianoteq's audio threads (65), so it can never get in Pianoteq's way.
- A slow client is never allowed to block capture: when more than 8 messages are queued for it, it misses blocks and the receiver sees a seq gap.
- Packets are marked DSCP EF ("voice", for Wi‑Fi WMM priority). That only helps when the client connects to `:8082` directly: through nginx, the client socket belongs to nginx.

### Receiver ([`listen.html`](../src/Pianoteq.Pwa/wwwroot/listen.html))
- The buffer target can be set: 128–2048 frames, default **1024 (21 ms)**. Playback starts once the buffer is filled to the target. An underrun plays silence until it is refilled.
- **Drift correction:** the Pi and the playback device have different clocks (~200 ppm apart). The player reads at a slightly adjusted rate with linear interpolation. It steers the queue's low point (per 250 ms) towards target/2, limited to ±0.1% (1.7 cents, inaudible). This replaced hard skips, which you could hear as a repeating tick.
- Hard cap: target + 100 ms. Beyond that the oldest audio is dropped ("lag drops").
- The page shows: queue now/min/max, underruns, lag drops, drift correction in ppm, frames/s in/consumed/output, seq gaps, packets/s and max arrival gap.
- **http vs https:** on http there is no AudioWorklet, so the page falls back to the deprecated ScriptProcessor. That runs on the page's main thread and can miss callbacks. https (own CA, installed once per device) would make it switch to AudioWorklet automatically. Not done yet.

### Findings (Dec 2026)
- **Crackle whose volume followed the notes:** this came from Pianoteq buffer 128 on the loopback. `snd-aloop` runs on the 4 ms kernel tick and takes ~192 frames per tick, so Pianoteq underran, giving 64-frame jumps. Buffer 256 fixed it: clean 440 Hz, no discontinuities.
- **arecord overruns:** fixed with a capture buffer of 1024. That is only headroom: arecord reads each period as soon as it's ready, so it adds no latency.
- **Jitter:** at the Pi itself (localhost client), the maximum gap between packets is 12 ms, steady, also while nginx serves the 10 MB PWA or Pianoteq loads a preset. At the client, Wi‑Fi adds spikes of 20–35 ms, more during big downloads over the same radio. At home the path was Pi Wi‑Fi → powerline → Ethernet → Wi‑Fi → phone. Same access point, Ethernet or the Pi as hotspot should be much better.
- Browser output latency (`probe.html`): PC Chrome base 10 ms / output 40 ms. iPad base 2.7 ms / output 8 ms.
- Tesla browser: refuses local IPs and names. Paused. See [pianoteq-wifi-tesla-brief.md](pianoteq-wifi-tesla-brief.md).

## On the road: Creative Stage Air V2 + Roland A‑49

- Plug in whenever: Pianoteq waits for the Stage Air and restarts when it is (re)plugged.
- **Volume:** in USB mode the Stage Air's buttons don't change the speaker's own volume. They send HID volume keys to the Pi. triggerhappy maps these to ALSA `PCM` on card `V2`: ±5% per step (auto-repeat while held), and mute toggles. The default is stored at 100% (0 dB) with `alsactl store`. It was 66% (−20 dB), which made it very quiet.
- The A‑49 needs no configuration.
- Remote control needs a network that the Pi and the phone share, for example `TheMoon`: then use `http://piano.local`. Without a network, Pianoteq starts with the last preset.
- Power: a Pi 5 needs a 5 V / 5 A (27 W) USB‑C supply or power bank. With a supply that doesn't offer 5 A (many 100 W laptop chargers top out at 3 A on 5 V), the Pi limits all USB ports together to 600 mA.

## Deploying (everything is in this repo)

```powershell
./deploy-pi.ps1              # Pi config + build arm64 image + ship + (re)start container
./deploy-pi.ps1 -SkipImage   # Pi config only
```

[`pi/setup.sh`](../pi/setup.sh) runs on the Pi. You can run it any number of times: it changes nothing that's already in place.
- It installs changed files and restarts only the affected service. Pianoteq is restarted only when its own start script or service changed, so a redeploy doesn't cut the sound.
- It creates the `-stageair` (and unused `-stream`) prefs if they're missing, removes the stream setup and enables linger.
- Missing packages it installs: `avahi-utils`, `iw`, `docker.io`.

| File in `pi/` | Installed as |
|---|---|
| `pianoteq-headless.sh`, `pianoteq.service` | `~/bin/`, `~/.config/systemd/user/` |
| `piano-mdns.sh`, `piano-mdns.service` | `~/bin/`, `~/.config/systemd/user/` |
| `triggerhappy-volume.conf`, `triggerhappy-override.conf` | `/etc/triggerhappy/triggers.d/stageair-volume.conf`, `/etc/systemd/system/triggerhappy.service.d/override.conf` |
| `wifi-powersave-off.conf` | `/etc/NetworkManager/conf.d/` |
| `pianoteq-usb-audio.rules` | `/etc/udev/rules.d/90-pianoteq-usb-audio.rules` |

- The image is built locally with `--platform linux/arm64` (the final stage has no `RUN`, so no emulation is needed). It is sent as `docker save` → `scp` → `docker load`, without a registry, so this works offline too.
- Not in git: the Pianoteq prefs (runtime state that Pianoteq rewrites), the ALSA mixer state (`/var/lib/alsa/asound.state`), Wi‑Fi profiles (they contain passwords), and the Pianoteq binary/licence.
