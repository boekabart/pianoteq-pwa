# Pianoteq over Wi-Fi to a browser (ultimately a Tesla Model X)

## Project brief / handoff for a local coding agent

This document describes the intended system, not an already validated implementation. Use it as the design brief for the existing local project. Inspect the repository, current Pianoteq launch/configuration and installed software before changing anything. Reuse working components rather than replacing them unnecessarily.

## 0. Status and learnings (2026-12-14)

Implementation details and measurements are in [RASPBERRY-PI.md](RASPBERRY-PI.md#browser-as-speaker-live-stream). Summary:

**Tesla: paused.** The Tesla browser refuses both the Pi's private IP and `piano.local`/`retropie.local` (it was on the same local Wi‑Fi). This is the risk in §11 ("may restrict access to private/local IP addresses"). Milestone A has not been run in the car. Next step, if resumed: host `probe.html` on a public HTTPS origin, to test the car's audio path on its own. Then a trusted hostname that resolves to the Pi (§11 options 2–3).

**Pivot: phone/iPad/PC as speaker.** The same pipeline makes any browser on the LAN the speaker. This is the current focus.

| Milestone | State |
|---|---|
| A: browser probe | Done: `http://piano.local/probe.html`. PC Chrome: base 10 ms / output 40 ms. iPad Safari: base 2.7 ms / output 8 ms. iOS needs `navigator.audioSession.type = 'playback'`, or silent mode mutes Web Audio. |
| B: ALSA loopback capture | Done. `snd-aloop` (`id=Loopback pcm_substreams=1`). Pianoteq plays to `hw:Loopback,0` at 48 kHz S16, and `arecord` captures `hw:Loopback,1,0`. Pianoteq is switched to the loopback only when no USB audio interface is present, so the Focusrite setup is untouched. |
| C: streaming server | Done: `pi/pianoteq-stream.py`, Python + `websockets` (asyncio), `arecord` subprocess, 128 frames/message with a `uint32` seq header, no compression, `SCHED_FIFO` 60, slow clients drop blocks, DSCP EF. nginx proxies `/audio`. |
| D: browser receiver | Working on http: `listen.html`. Bounded ring buffer, adaptive-rate drift correction, diagnostics. On http it uses ScriptProcessor. AudioWorklet (needs https) is coded but not yet served. |
| E: measurements | Partly done, see below. Key-to-sound latency has not been measured acoustically. |

**Learnings:**
1. **The `snd-aloop` timer is the kernel tick.** With HZ=250, the loopback moves ~192 frames every 4 ms, no matter what period you ask for. With a Pianoteq period of 128 (buffer 384), Pianoteq underruns. The captured audio then has 64-frame jumps, which sounds like crackle whose loudness follows the keys. Pianoteq **period 256** (buffer 768) fixes it: verified as a clean 440 Hz tone with zero discontinuities. The capture side needs headroom too: `arecord` buffer 1024 (it reads per 128-frame period, so this adds no latency).
2. **Verify the stream offline, not by ear.** Record the WebSocket on a PC, send a note via JSON-RPC `midiSend`, then check the dominant frequency, the sample-to-sample smoothness and the positions of the discontinuities. Periodic sidebands around the fundamental (±47 Hz here) gave the problem away. Warn the listener before injecting test notes.
3. **Clock drift is real, and hard skips are audible.** Dropping excess audio in one jump gave a repeating tick every ~3 s. Reading at a slightly adjusted rate with linear interpolation fixes it: the queue's low point per 250 ms is steered to target/2, clamped to ±0.1%. The measured Pi stream rate is 48008 frames/s (+171 ppm against the PC clock).
4. **The Pi side is not the jitter source.** A localhost client measures a steady maximum of 12 ms between packets, also while nginx serves the 10 MB PWA or Pianoteq loads a preset. At the client, home Wi‑Fi (Pi → AP → powerline → Ethernet → AP → phone) adds 20–35 ms spikes, more during big downloads over the Pi's radio. Wi‑Fi power save on the Pi is now off. Real-time priority for the streamer didn't change the client-side numbers. DSCP EF marking has not been verified yet (it only applies on direct `:8082` connections, because nginx owns the client socket).
5. **ScriptProcessor on http is the weak link.** On desktop Chrome it misses main-thread callbacks, so the queue drifts upward and there are gaps the stats don't see. A default buffer of 1024 frames (21 ms) is needed on http. Next step: HTTPS with an own CA (installed once per device) → AudioWorklet → smaller buffers. Option 2 in §9 (owned domain + public certificate) also works without installing anything on devices.
6. **Cost when idle:** about 0.2% of the Pi with no client connected. Pianoteq's audio threads (RR 65) outrank the streamer (FIFO 60).

## 1. Objective

Play a physical MIDI keyboard through Pianoteq running on a Raspberry Pi 5, and hear the synthesized piano through a web browser over the local network with sufficiently low latency for live playing. The ultimate goal is to use the premium audio system of an older Tesla Model X as the loudspeaker, without Bluetooth or an FM transmitter.

The first milestone is entirely at home: Raspberry Pi + existing MIDI keyboard + Windows PC browser on the same LAN. Only after this works well should we test in the car.

The application is a **live musical instrument**, not a conventional audio streaming service. A stable stream that is 100 ms late is a failure for the intended purpose. Prefer bounded latency and occasional recovery from a glitch over an ever-growing playback buffer.

## 2. Existing equipment and constraints

- Raspberry Pi 5 running Pianoteq 9 (headless setup). Inspect the actual OS, kernel, audio backend, service/launch configuration and Pianoteq settings on the Pi.
- Roland A-49 USB MIDI keyboard (the initial conversation said A-40; A-49 is the presumed actual model). Powered from the Pi; USB MIDI input is already working.
- Focusrite Scarlett Solo 4th Gen USB audio interface: the existing low-latency baseline. Preserve this configuration as a reversible fallback and reference for measurements.
- A Creative Stage Air V2 soundbar was tried; it appears to introduce perceptible latency even through AUX. Its internal latency has not been measured. A guitar amplifier appeared more responsive. The soundbar is not part of this network solution.
- Windows PC with Chrome/Edge for the initial browser receiver test. Use wired headphones or a low-latency wired audio output, not Bluetooth.
- Tesla Model X 100D, model year 2017, with no working FM tuner. MCU2 is presumed but must be confirmed on the car. Browser/audio capabilities depend on its actual firmware.
- Starlink Mini (described as v2 by the owner) in the car, providing a Wi-Fi hotspot. The intended audio path is local client-to-client LAN traffic, **not satellite internet**. Confirm that the actual router configuration permits peer communication and that the Tesla stays connected.
- No new hardware should be necessary for the initial POC.
- User is comfortable with Linux, networking, C#, ASP.NET Core, JavaScript and software development. Favor simple, inspectable, maintainable components over a large streaming framework.

## 3. Architecture

```mermaid
flowchart TD
    K[Roland A-49 USB MIDI keyboard] -->|USB MIDI| P[Pianoteq 9 on Raspberry Pi 5]
    P -->|ALSA PCM| L[ALSA snd-aloop virtual sound card]
    L -->|Capture stereo PCM| S[Local streaming server on Pi]
    S -->|Binary WebSocket over LAN| B[Browser receiver]
    B --> J[Small bounded jitter / ring buffer]
    J --> W[Web Audio API / AudioWorklet]
    W --> O[Browser audio output]
    P -. Existing alternative output .-> F[Focusrite Scarlett Solo]
```

Home deployment: the receiver is Chrome/Edge on the Windows PC, initially via Ethernet, subsequently via Wi-Fi. Car deployment: the receiver is the Tesla browser, using its built-in audio system. The network is the Starlink Mini's local Wi-Fi network or, if needed, a separate local AP/router. The Focusrite is not necessary in the final network audio path.

Do not assume the diagram implies simultaneous playback on the Focusrite and loopback; that is an optional measurement aid and requires explicit routing or duplication.

### Why raw PCM over WebSocket first?

- 48,000 Hz, signed 16-bit little-endian, stereo interleaved PCM is 192,000 bytes/s = 1.536 Mbit/s before protocol overhead. This is trivial for a healthy LAN.
- No encoder/decoder delay, no media container, no HLS/DASH segments, no conventional media-player prebuffering.
- Browser receives binary messages and feeds a custom small buffer.
- Straightforward diagnostics and easy to prototype.
- TCP/WebSocket is not a real-time transport: retransmission, head-of-line blocking and browser scheduling can cause delay spikes. Keep the application queues bounded and explicitly recover from stale audio. If this becomes a fundamental limitation, investigate WebRTC as a separate experiment, not as the initial implementation.

## 4. Latency goals

Measure **key press to audible sound** if feasible. Distinguish that from Pi capture-to-browser render, browser-reported latency and relative delay against the existing Focusrite baseline.

| Stage | Optimistic engineering budget (not measured) |
| --- | ---: |
| USB MIDI and scheduling | ~1 ms |
| Pianoteq rendering / period | ~3 ms |
| ALSA loopback capture / packetization | ~3 ms |
| Local network / WebSocket dispatch | ~3 ms |
| Receiver jitter buffer | ~5 ms |
| Browser + device output pipeline | ~10 ms, entirely unverified for Tesla |
| Total | ~25 ms |

These are illustrative allocations, not guaranteed additive measurements. Actual period sizes, capture scheduling, browser render quantum, device buffering and possible overlap change the result. The browser/car output stage could alone be tens of milliseconds or more.

- Aim for ~20–25 ms or less total at home; lower is better (ideally approaching the direct Focusrite experience).
- Compare objectively with the existing Focusrite setup. The incremental delay matters as much as the absolute number.
- Report typical delay, variation and worst-case/percentile behavior rather than only an average.
- Subjective playable feel is the final criterion; 25 ms may already feel too slow to the player.
- No long-term growth in latency. Stable operation for at least 15–30 minutes, including silence, bursts of playing and CPU/network load.
- Target zero audible dropouts during normal LAN use; log underruns and recovery events when stressing the system.

## 5. Milestone A: validate the browser's own audio output

Before implementing or debugging streaming, serve a tiny test page that generates a short click/beep locally in the browser. Have an explicit user gesture to initialize/resume AudioContext. Display:

- `sampleRate`
- `baseLatency` and `outputLatency`, when supported (in milliseconds; unavailable must remain unavailable, not zero)
- `window.isSecureContext`
- AudioWorklet availability
- AudioContext state and any initialization errors

Example minimal page logic:

```js
let ctx;
async function initialize() {
  ctx = new AudioContext({ latencyHint: 'interactive', sampleRate: 48000 });
  await ctx.resume();
  console.log({
    sampleRate: ctx.sampleRate,
    baseLatencyMs: ctx.baseLatency == null ? null : ctx.baseLatency * 1000,
    outputLatencyMs: ctx.outputLatency == null ? null : ctx.outputLatency * 1000,
    audioWorklet: !!ctx.audioWorklet,
    secureContext: window.isSecureContext
  });
}
function click() {
  if (!ctx || ctx.state !== 'running') return;
  const t = ctx.currentTime;
  const osc = ctx.createOscillator();
  const gain = ctx.createGain();
  osc.frequency.value = 1000;
  gain.gain.setValueAtTime(0.08, t);
  gain.gain.exponentialRampToValueAtTime(0.001, t + 0.035);
  osc.connect(gain).connect(ctx.destination);
  osc.start(t);
  osc.stop(t + 0.04);
}
// Wire initialize() to a Start button and click() to a pointerdown event.
```

Run this on the PC and, independently, in the parked Tesla as early as practical. For the Tesla, the initial page can be publicly hosted over HTTPS if local access fails. This test does not require the Pi or streaming to be working.

Browser latency properties are diagnostic estimates, not physical acoustic measurements. Touchscreen input latency also affects a tap-to-sound test; it is not part of the final MIDI path. A delayed click is a warning, not conclusive isolation of the audio pipeline. Test repeated scheduled clicks or a measurement setup if the result is borderline.

## 6. Milestone B: capture Pianoteq PCM on the Pi

### ALSA loopback

On a Debian/Raspberry Pi OS-like system, if the tools/module are available:

```bash
sudo apt install alsa-utils
sudo modprobe snd-aloop
aplay -l
arecord -l
cat /proc/asound/cards
```

Typical snd-aloop routing: playback `hw:Loopback,0,0` is paired with capture `hw:Loopback,1,0`. Confirm actual names and subdevices rather than hardcoding numeric card indexes (they can change after reboot).

Configure Pianoteq to output to the chosen ALSA loopback playback endpoint at 48 kHz, stereo, with an initial period/buffer setting of 128 samples where supported. Try 64, 128 and 256 as needed. Keep the current Focusrite configuration documented so it can be restored. Avoid adding PipeWire/PulseAudio or a generic software mixer solely for this experiment if direct ALSA already works.

Important: ALSA loopback endpoints must agree on negotiated PCM format, sample rate and channels. Pianoteq may choose a format other than S16_LE. Inspect the actual format and `/proc/asound/.../hw_params`; use a deliberate conversion step if required (e.g. ALSA plug layer or a small explicit conversion in the capture process). Check startup order and handle incompatible parameters without silently resampling or changing buffer sizes. Do not assume both streams can independently negotiate arbitrary formats.

### Initial capture implementation

A quick prototype can use an `arecord` subprocess:

```bash
arecord -D hw:Loopback,1,0 -t raw -f S16_LE -c 2 -r 48000 \
  --period-size=128 --buffer-size=512 -
```

This is an illustrative command, conditional on the actual loopback format and device capabilities. For production-quality low latency, verify that ALSA, `arecord`, the pipe and the language runtime really deliver small reads promptly. A requested 128-frame period is not proof of actual 128-frame delivery. Check negotiated hardware parameters and packet timing. If a pipe/process is a bottleneck, use direct libasound capture (`snd_pcm_readi`) or an existing native audio binding. Avoid large buffered reads and accumulating stdout.

For debugging independently of Pianoteq, feed a known WAV/test impulse/click train to the loopback playback endpoint, or generate a real-time paced test stream on the server. Do not send an entire file faster than real time and interpret that as live streaming.

## 7. Milestone C: streaming server

Implementation choice: use whatever fits the existing repository. A Python + aiohttp prototype is fine; ASP.NET Core with WebSockets and a capture BackgroundService is equally appropriate, especially if already being developed. Do not introduce a second application stack unnecessarily.

Server requirements:

- Serve the receiver HTML/JS/worklet and a WebSocket endpoint (e.g. `/audio`) from the Pi.
- Bind to the intended LAN interface or `0.0.0.0` for the controlled LAN test, and restrict access using the local firewall as appropriate. Do not expose the streaming port directly to the public internet.
- Capture once and deliver live binary PCM to connected receivers. One receiver is sufficient initially.
- Initial wire format: S16_LE, stereo interleaved, 48 kHz. Explicitly communicate or document the stream format. Negotiate or reject mismatches.
- Start with 128 or 256 frames per WebSocket message; preserve complete frames and accumulate partial reads correctly, but do not wait for unnecessarily large blocks.
- Disable WebSocket per-message compression for PCM. Verify low-delay socket behavior (`TCP_NODELAY` if relevant/available).
- Keep per-client application send queues tightly bounded; a slow receiver must never block the capture loop or another receiver.
- Discard stale blocks rather than allowing lag to increase. Data already enqueued in TCP cannot be recalled: detect persistent backpressure or stale sessions and reset/reconnect if necessary.
- Consider a small binary header with protocol version, sequence number and sample-frame counter, especially for measuring gaps and debugging. Keep it simple and document endianness/size. A monotonic timestamp can help diagnose server timing, but clocks on Pi and PC are not directly comparable without synchronization.
- Capture continues in real time during silence; avoid silence suppression in the first version.
- Handle capture errors (including ALSA XRUN), client disconnects and reconnects cleanly. Avoid busy loops and unbounded memory allocations.
- Use diagnostic logs/metrics, not per-packet console logging in the normal hot path.

PCM reference table (4 bytes/frame):

| Frames per message | PCM payload | Audio duration | Messages/sec |
| ---: | ---: | ---: | ---: |
| 64 | 256 B | 1.33 ms | 750 |
| 128 | 512 B | 2.67 ms | 375 |
| 256 | 1,024 B | 5.33 ms | 187.5 |
| 512 | 2,048 B | 10.67 ms | 93.75 |

Start with 128 or 256 and benchmark. Smaller packets are not automatically faster if wakeups and browser message dispatch create additional jitter.

## 8. Milestone D: browser receiver

Use a small vanilla JavaScript frontend and Web Audio API. No large frontend framework is needed. The receiver should be easy to use on the Tesla touchscreen while parked.

### Audio path

1. User clicks Start, initializing/resuming an AudioContext with `latencyHint: 'interactive'`.
2. Load an AudioWorklet module and open a binary WebSocket (`binaryType = 'arraybuffer'`).
3. Parse incoming PCM messages and transfer or otherwise feed samples to the worklet. Convert signed 16-bit samples to float in [-1, 1], deinterleave stereo correctly.
4. Store frames in a bounded ring buffer; start rendering after a configurable target prefill.
5. The AudioWorklet consumes frames at the actual AudioContext sample rate and supplies output in the render callback. Use actual output block lengths, not assumptions about a permanently fixed render quantum. Keep the worklet real-time friendly: no blocking, minimal allocations, no per-render logging.
6. On underrun, fill with silence (short fades if useful), count the event, and resume after sufficient prefill. Avoid a tight cycle of underflow/restart.
7. On sustained overflow or excess lag, discard the oldest audio, recover to the target buffer, and count the event. Do not grow the buffer indefinitely.

Initial approach: use transferable ArrayBuffers via `AudioWorkletNode.port.postMessage`; this avoids requiring cross-origin isolation for SharedArrayBuffer. Benchmark allocation/dispatch overhead. SharedArrayBuffer + Atomics can be a later optimization if supported and correctly served with COOP/COEP headers. Do not block the worklet thread waiting on data.

### Jitter buffer

Expose an adjustable target (in frames or milliseconds). Start with 512 frames (~10.67 ms), then decrease to 256 (~5.33 ms), and then 128 (~2.67 ms) if stable. Larger choices are useful for diagnosis.

| Target frames | Duration at 48 kHz |
| ---: | ---: |
| 128 | 2.67 ms |
| 256 | 5.33 ms |
| 512 | 10.67 ms |
| 1024 | 21.33 ms |
| 2048 | 42.67 ms |

Set a separate hard upper limit on queued audio and explicitly document the recovery policy. Include pending worklet messages and server/TCP backlog in the analysis: a small visible ring buffer alone does not guarantee low end-to-end delay.

### Clock drift and resampling

The Pi and the playback device run on different clocks, even when both nominally operate at 48 kHz. Without correction, the buffer may slowly grow or drain.

- Verify the AudioContext's actual sample rate. If 48 kHz cannot be obtained, explicitly resample or reject with an actionable diagnostic in the first prototype. Do not play 48 kHz frames directly at another rate.
- For a short POC, occasional frame drop/duplication with smoothing can suffice. Log these corrections and distinguish them from actual loss.
- For a robust musical implementation, use a small adaptive resampler or other smooth clock-drift correction based on low-pass-filtered ring-buffer occupancy. Keep adjustment slow and bounded so it does not create audible pitch modulation or clicks. Avoid aggressive buffer changes in response to individual packet arrivals.
- Test sustained notes, silence, and at least 15–30 minutes of playback to verify drift behavior.

### Minimal UI / diagnostics

- Start / Stop / Reconnect
- Local click (no network audio involved)
- Jitter target selection
- Connection status and stream format
- Actual AudioContext sample rate and supported latency properties
- Current / minimum / maximum queue occupancy (frames and ms)
- Underruns, dropped frames, sequence gaps, drift corrections
- Received bytes/packets per second, arrival jitter, reconnects
- Capture-to-send timings and server queue depth (where available)
- Secure context / AudioWorklet capability / initialization errors

Update the visible statistics at a modest rate (e.g. 2–5 times/s), not on every audio message. The receiver should recover gracefully from browser suspend/resume and network disconnect, discarding old audio. Provide an obvious stop control.

## 9. HTTPS / local browser security

AudioWorklet requires a secure context in normal browsers. `http://192.168.x.x:8080` from another machine is normally not a secure context, even on a trusted LAN.

### Home POC: temporary dedicated Chrome profile

On Windows PowerShell, with the actual Pi IP substituted:

```powershell
$ip = '192.168.1.123'
$origin = "http://${ip}:8080"
& "$env:ProgramFiles\Google\Chrome\Application\chrome.exe" `
  --user-data-dir="$env:TEMP\pianoteq-wifi-test" `
  --unsafely-treat-insecure-origin-as-secure="$origin" `
  "$origin"
```

Use a separate test profile exclusively for this LAN origin. Do not weaken the normal browser profile, use the test profile for unrelated browsing, or disable certificate checks globally. Adjust the executable path for the installed browser. Verify `window.isSecureContext` and actual AudioWorklet support.

### Proper deployment

For Tesla we cannot assume browser command-line switches or custom CA installation are available. Prefer a genuinely trusted HTTPS origin and WSS endpoint, ideally both same-origin and local to the Pi. A possible architecture is an owned public hostname, a publicly trusted certificate obtained through DNS validation, and local DNS resolving the hostname to the Pi. Whether that works with the Tesla browser and Starlink DNS is an experiment, not a confirmed solution. Keep TLS private keys on the server. Do not assume that hosting the frontend publicly allows it to connect to an arbitrary local insecure WebSocket: mixed-content rules, certificate validation and browser local-network access policies may block it.

An optional compatibility-only fallback is the deprecated `ScriptProcessorNode` on plain HTTP, if the browser still implements it. This runs on the main thread, has larger typical buffers and is not the preferred design; only try it if AudioWorklet is unavailable and measure its latency separately. Do not build the main implementation around it.

## 10. Milestone E: home test plan

1. Record the current direct Focusrite latency/subjective feel before changing Pianoteq output.
2. Run the browser-local click test with a wired output, checking capability flags and reported latency.
3. Verify that known PCM can travel through ALSA loopback and be captured with the intended format and periods. Check for XRUNs and verify actual capture cadence.
4. Test server -> PC using a known real-time click/impulse stream, without Pianoteq. Validate stereo, pitch, underrun counters and buffer behavior.
5. Test the full chain using live Roland MIDI and Pianoteq.
6. Start with Pi and PC wired to Ethernet (if practical), then Pi wired + PC Wi-Fi, then both on Wi-Fi (representative of the car).
7. Try jitter targets of 1024/512/256/128 frames and packet sizes of 128/256 frames; compare stability and latency. Change one parameter at a time.
8. Test sustained playing, silence, rapid note sequences, CPU load and competing Wi-Fi traffic; run long enough to reveal clock drift.
9. Test reconnection and browser suspend/resume, checking that the listener returns to live audio rather than catching up through stale audio.
10. Restore the original Focusrite configuration and verify the existing instrument still works.

### Measuring actual delay

- Best relative test: play the same known click/impulse through a direct low-latency reference path and the browser path simultaneously (split a common source or use explicitly duplicated routing). Capture both analog outputs on separate synchronized channels of a recorder/interface if suitable hardware is available, or record both speakers at similar acoustic distances with a single microphone. Use low levels and correct line-level inputs; never connect amplified speaker outputs directly to an interface.
- Compare impulse onset times or use cross-correlation. Repeat many times. A single microphone can make it difficult to identify which impulse is which; use separate baseline runs or a two-channel recording if necessary. Account for acoustic propagation (~2.9 ms per meter).
- For absolute MIDI-to-sound latency, record a repeatable physical key/trigger reference and the resulting acoustic/audio signal on a shared timebase, or use a properly synchronized MIDI/audio measurement system. A phone slow-motion recording is a rough alternative, limited by frame rate and possible audio/video synchronization offsets.
- Packet timestamps, queue duration and Web Audio latency estimates are useful for isolating causes, but are not an end-to-end acoustic measurement. Do not subtract unrelated machine timestamps without synchronization.
- Report median, spread/percentiles and any glitches, along with exact configuration and browser/output device.

## 11. Milestone F: Tesla + Starlink integration

### Network plan

Connect both the Pi and the Tesla to the Starlink Mini's local Wi-Fi. Verify local client-to-client traffic (with another device first if needed). No audio data should need to traverse Starlink's satellite uplink or any public relay. Use the normal non-isolated network, not an isolated guest network. Verify actual router behavior when internet is unavailable; do not assume every mode/firmware keeps the hotspot active. If required, use a separate local router/AP with Starlink as upstream internet, or the Pi as an AP with a suitable second interface for upstream connectivity.

### Tesla-specific risks (unverified on this particular car)

- Tesla firmware may restrict access to private/local IP addresses from its browser. Try a simple local HTTP/HTTPS test page before debugging WebSockets or the worklet.
- Tesla may not use a custom DNS resolver as expected, may enforce local network restrictions, or may route browser traffic differently. Validate rather than assuming ordinary Chrome behavior.
- Tesla browser support for AudioWorklet, WebSocket, outputLatency and other APIs depends on firmware. Feature-detect on the actual vehicle.
- The browser audio pipeline may have large fixed buffering or DSP delay. It may make live playing impossible even when the network is excellent.
- The vehicle may pause browser playback, suspend the browser, change the output audio source or disconnect Wi-Fi. Test in Park. The project is for parked use/passenger use where lawful and safe, not interaction by a driver while driving.

### Possible approaches if local access is blocked

In increasing order of complexity, test:

1. Direct private IP access, if permitted on the actual firmware.
2. Own hostname + local DNS + trusted TLS certificate, if accepted.
3. A controlled local AP/router approach inspired by Tesla Android's networking (research current implementation). Some implementations have used local routing/redirects for a publicly addressed hostname; use only addresses/domains you control and do not hijack arbitrary public IP addresses. Starlink's stock router may not provide the required DNS/routing customization.
4. WebRTC as a separate alternative transport (direct peer-to-peer where possible, no TURN relay in the desired local audio path). Its browser/codec jitter buffers may be larger or less controllable, so benchmark rather than assuming it is faster.
5. Public internet relay only as a diagnostic or non-live fallback. It adds network latency, variable satellite/cellular paths, and security complexity; not the intended live-piano architecture.

Related project worth examining: Tesla Android, https://github.com/tesla-android and https://teslaandroid.com/ . Prior discussion identified it as a precedent for browser-based audio streaming to a Tesla, including PCM audio. Verify its current source/release notes and compatibility; this is evidence of a possible approach, not proof of low enough latency on this car.

### Car test sequence

- While parked, confirm the MCU/firmware and run the standalone browser click page over a trusted reachable origin. Verify sound actually plays via the car audio system.
- Verify local connectivity and HTTPS/WSS/worklet support on the intended Starlink network.
- Try a known real-time click stream; measure behavior before adding Pianoteq.
- Run the full MIDI/Pianoteq test. Tune jitter target and packet size without hiding glitches behind large buffers.
- Test with Starlink online and, if practical, with satellite internet unavailable but the local network still up. Ensure the stream is local.
- Compare subjective playability and measurable latency against the home baseline. If Tesla's audio pipeline dominates the latency, stop optimizing Wi-Fi; the remaining bottleneck may not be controllable from JavaScript.

## 12. Deliverables / definition of done

For the first local milestone, deliver:

- A working, documented Pi-side PCM capture + WebSocket server.
- A browser receiver with explicit Start/Stop, local click, bounded configurable buffering and useful diagnostics.
- Reproducible launch and configuration commands for the Pi and PC, including secure-context handling.
- A reversible Pianoteq/ALSA configuration; do not break the existing Focusrite setup.
- A short test report with actual negotiated PCM format, packet cadence, buffer settings, measured or honestly unmeasured latency, underruns, drift and results on Ethernet/Wi-Fi.
- A clear decision on whether local playback is sufficiently responsive to justify moving on to Tesla tests.

Later, deliver Tesla-specific network/TLS configuration and measured compatibility/latency results. Do not claim Tesla support or target latency until tested on the real vehicle.

## 13. Implementation priorities for the coding agent

1. Inspect existing work and current Pi configuration. Reuse what works.
2. Implement or verify the standalone browser latency/capability probe early; make it independently hostable.
3. Establish reliable small-block capture at the actual negotiated ALSA format.
4. Stream raw PCM to the PC browser with bounded latency, observable queues and explicit recovery.
5. Benchmark and optimize based on measured bottlenecks, especially capture buffering, browser scheduling and output latency.
6. Handle clock drift and sustained playback robustly before adding complexity.
7. Only then tackle Tesla-specific network/browser security restrictions and actual in-car testing.

Avoid spending time on compression, user accounts, polished UI, cloud infrastructure, multiroom synchronization, or elaborate protocols until live playability has been demonstrated. Keep the project local, simple and measurable.
