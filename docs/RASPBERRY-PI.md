# Raspberry Pi: the Pianoteq box

How the Pi that runs Pianoteq is set up, and how this repo talks to it.

## Overview

```
Roland digital piano ──USB (MIDI)──┐
                                   ▼
                     Raspberry Pi 5 "retropie" (192.168.86.30)
                     Pianoteq 9 --headless --serve 0.0.0.0:8081
                                   │ USB (audio, ALSA direct hw)
                                   ▼
                     Focusrite Scarlett Solo 4th Gen ──► speakers/headphones

Phone/PC ──HTTP──► http://retropie.local  (nginx in Docker on the Pi, port 80)
                     ├─ /         → PWA files
                     └─ /jsonrpc  → Pianoteq :8081
```

- The piano sends MIDI over USB. Pianoteq listens to every MIDI input (`listen-all="1"`), so any keyboard you plug in works without configuration.
- Pianoteq does the sound synthesis and plays through the Scarlett Solo.
- Pianoteq runs without a GUI. You control it remotely through its built-in JSON-RPC server on port 8081. The PWA in this repo is one such client.

## Hardware

| Part | Details |
|---|---|
| Board | Raspberry Pi 5 Model B, 8 GB |
| Audio out | Focusrite Scarlett Solo 4th Gen (USB) |
| MIDI in | Roland Digital Piano (USB, also exposes an audio interface, which isn't used) |
| Network | Wi‑Fi `wlan0`, DHCP, normally `192.168.86.30`. Avahi announces `retropie.local` on every network, plus the alias `piano.local` (user service `piano-mdns`, [`pi/piano-mdns.sh`](../pi/piano-mdns.sh), follows IP changes) |

## OS

- Raspberry Pi OS / Debian 12 (bookworm), aarch64, stock `rpi-2712` kernel (6.12, `PREEMPT`, not RT).
- RetroPie is also installed (EmulationStation autostarts on tty1). It has nothing to do with Pianoteq. Hence the hostname.
- No PulseAudio, PipeWire or JACK. Pianoteq opens the ALSA hardware device directly.
- Real-time limits for the `audio` group (`/etc/security/limits.d/`): `rtprio 95`, `memlock unlimited`, `nice -10`. User `bart` is in `audio`.
- SSH: `ssh retropie` (user `bart`).

## Pianoteq

| What | Where |
|---|---|
| Binary | `~/pianoteq/Pianoteq 9` (version 9.1.0, aarch64; installer `~/pianoteq_setup_v910.tar.xz`) |
| Start script | `~/bin/pianoteq-headless.sh` |
| Service | systemd **user** unit `~/.config/systemd/user/pianoteq.service` |
| Preferences | `~/.config/Modartt/Pianoteq91.prefs` (audio device, MIDI, favourites, last preset) |
| Presets / addons / MIDI archive | `~/.local/share/Modartt/Pianoteq/{Presets,Addons,Archive}` |

### Service

```ini
[Unit]
Description=Pianoteq Headless
After=sound.target

[Service]
ExecStart=%h/bin/pianoteq-headless.sh
Restart=on-failure
Nice=-10

[Install]
WantedBy=default.target
```

The user `bart` has linger enabled (`loginctl enable-linger bart`), so the user service starts at boot without a login.

```sh
systemctl --user status pianoteq
systemctl --user restart pianoteq
journalctl --user -u pianoteq -f
```

### Audio settings (in the prefs)

- ALSA, device `Scarlett Solo 4th Gen, USB Audio; Direct hardware device without any conversions`
- 44100 Hz, buffer 256 samples (≈5.8 ms)

To change the audio device you edit the `<VALUE name="audio-setup">` block in the prefs while Pianoteq is stopped. The JSON-RPC API can read the device settings (`getAudioDeviceInfo`, `getListOfAudioDevices`) but can't set them. Pianoteq lists audio devices only when it starts, so restart it after you plug in a new interface.

Quick check from any machine:

```sh
curl -s http://192.168.86.30:8081/jsonrpc -H 'Content-Type: application/json' \
  -d '{"jsonrpc":"2.0","method":"getAudioDeviceInfo","params":[],"id":1}'
```

`"status":"running"` means audio is flowing. `"stopped"` usually means the configured device isn't connected.

## Remote control

- **Pianoteq.Pwa (this repo):** a Blazor WASM app. nginx (Docker image from this repo) serves it and proxies `/jsonrpc` to Pianoteq. Because the app calls its own origin, it needs no CORS settings and no hard-coded IP, and the browser has no mixed-content warnings to raise.
  - **On the Pi:** container `pianoteq-pwa`, port 80, `--add-host pianoteq:host-gateway` → **http://piano.local** (or http://retropie.local). Works on any network the Pi and the phone share.
  - **Elsewhere** (`docker-compose up -d` / `deploy.ps1`, port 8080) still works. There `pianoteq` points at `192.168.86.30`.
  - The bare hostname `retropie` doesn't work: it resolves only through the home router (`retropie.lan`), and Chrome blocks it as insecure. `retropie.local` and IPs work.
- **`~/remote-for-pianoteq`** on the Pi: an older third-party remote (vanilla JS) with nginx/lighttpd sample configs. Nothing serves it.

## Deploying (everything is in this repo)

```powershell
./deploy-pi.ps1              # Pi config + build arm64 image + ship + (re)start container
./deploy-pi.ps1 -SkipImage   # Pi config only
```

- [`pi/`](../pi) holds the user service, the start script and [`setup.sh`](../pi/setup.sh). `setup.sh` is idempotent: it installs changed files, restarts Pianoteq only when something changed, enables linger, creates the Stage Air prefs if they're missing, and installs `docker.io` if it's missing.
- The image is built locally with `--platform linux/arm64` (the final stage has no `RUN`, so no emulation is needed), then sent as `docker save` → `scp` → `docker load`. No registry is involved, so it works offline too.
- Not in git: the Pianoteq prefs (runtime state that Pianoteq rewrites) and the Pianoteq binary/licence.

## On the road: Creative Stage Air V2

The goal: take the Pi, a Creative Stage Air V2 (speaker) and a Roland A‑49 controller on the road.

The Stage Air supports **only 48 kHz / 16-bit**, so the home prefs (44.1 kHz) can't drive it. There are two prefs files, and the start script picks one by which USB interface is connected:

| Connected | Prefs | Audio |
|---|---|---|
| Scarlett Solo (wins if both are connected) | `Pianoteq91.prefs` | 44.1 kHz / 256 |
| Stage Air V2 | `Pianoteq91-stageair.prefs` | 48 kHz / 256 |

[`pi/pianoteq-headless.sh`](../pi/pianoteq-headless.sh) → `~/bin/pianoteq-headless.sh`:

```sh
#!/bin/sh
P=/home/bart/.config/Modartt
PREFS=$P/Pianoteq91.prefs
for i in $(seq 15); do   # USB audio may enumerate after this service starts
  grep -q Scarlett /proc/asound/cards && break
  grep -q "Stage Air" /proc/asound/cards && { PREFS=$P/Pianoteq91-stageair.prefs; break; }
  sleep 1
done
echo "Using $PREFS"
exec "/home/bart/pianoteq/Pianoteq 9" --headless --serve 0.0.0.0:8081 --prefs "$PREFS"
```

The journal shows which prefs were used (`Using …`). Backups of the originals from before this change: `Pianoteq91.prefs.bak-20261214` and `pianoteq-headless.sh.bak-20261214`.

Notes:
- If you swap interfaces, run `systemctl --user restart pianoteq` or reboot.
- Each prefs file has its own favourites and last preset, and they drift apart. Copy them over if that matters.
- The A‑49 needs no configuration: Pianoteq listens to every MIDI input.
- Volume: the Stage Air has its own volume knob. ALSA `PCM` (`amixer -c V2 sset PCM 100%`) is at 66% by default.
- Remote control on the road needs a network. The Pi joins only known Wi‑Fi networks (NetworkManager profiles, `nmcli con show`), including the Starlink hotspot `TheMoon`, and the PWA is then at `http://retropie.local`. Without a network, Pianoteq starts with the last preset.
- Power: a Pi 5 needs a 5 V/5 A (27 W) USB‑C supply or power bank. USB audio and MIDI devices draw power from the Pi as well.

## Browser as speaker (phone/iPad/PC): live stream

With no USB audio interface connected, Pianoteq plays to an ALSA loopback card. The stream service sends that audio to the browser. Open **http://piano.local/listen.html** and press Start.

```
Pianoteq ─► hw:Loopback,0 (snd-aloop, 48 kHz S16, period 256) ─► hw:Loopback,1 ─► arecord ─► pianoteq-stream.py (:8082)
          ─► nginx /audio (WebSocket) ─► listen.html: bounded jitter buffer ─► AudioWorklet (https) / ScriptProcessor (http)
```

- Wire format: one message per 128 frames: `uint32 LE seq` followed by S16_LE stereo at 48 kHz (375 msg/s, ~1.5 Mbit/s).
- Pianoteq **must** use buffer 256 on the loopback. `snd-aloop` runs on the 4 ms kernel tick (HZ=250) and takes ~192 frames per tick. With 128 Pianoteq underruns, and the stream gets 64-frame jumps that sound like crackle whose volume follows the notes.
- Receiver: an underrun plays silence until the buffer is refilled to the target. Lag control: if the queue stays more than 5 ms above the target for 250 ms, the excess is dropped. Hard cap: target + 100 ms.
- Wi‑Fi power save is off (`/etc/NetworkManager/conf.d/wifi-powersave-off.conf`), because it causes latency spikes.
- On http the receiver has no AudioWorklet and falls back to ScriptProcessor (256), which adds latency. https is the next step.
- iOS: the page sets `navigator.audioSession.type = 'playback'`, so it plays in silent mode too.
- `probe.html` measures the browser's own output latency without the stream.
