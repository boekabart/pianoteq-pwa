#!/usr/bin/env python3
"""Streams Pianoteq's output (ALSA loopback capture) as raw PCM over a WebSocket on :8082.

nginx proxies wss://piano.local/audio here. Wire format, one binary message per block:
  uint32 LE sequence number, then FRAMES frames of S16_LE stereo interleaved, 48 kHz.
Capture runs continuously (no silence suppression), so the receiver's clock sees a steady stream.
"""
import asyncio
import socket
import struct

import websockets

FRAMES = 128                      # 2.67 ms per message
BLOCK = FRAMES * 4                # bytes: 2 channels x 2 bytes
MAX_BACKLOG = 8 * (BLOCK + 8)     # per-client bytes queued in userspace; beyond that, drop blocks
ARECORD = ["arecord", "-q", "-D", "hw:Loopback,1,0", "-t", "raw", "-f", "S16_LE", "-c", "2", "-r", "48000",
           f"--period-size={FRAMES}", f"--buffer-size={FRAMES * 8}"]  # headroom for 4 ms aloop ticks; adds no latency

clients = set()


async def capture():
    while True:
        proc = await asyncio.create_subprocess_exec(*ARECORD, stdout=asyncio.subprocess.PIPE)
        seq = 0
        try:
            while True:
                pcm = await proc.stdout.readexactly(BLOCK)
                msg = struct.pack("<I", seq) + pcm
                seq = (seq + 1) & 0xFFFFFFFF
                # A slow client never blocks capture or other clients: it just misses blocks (seq gap).
                websockets.broadcast(
                    [c for c in clients if c.transport.get_write_buffer_size() < MAX_BACKLOG], msg)
        except asyncio.IncompleteReadError:
            pass  # arecord died (e.g. format clash with Pianoteq); restart below
        finally:
            if proc.returncode is None:
                proc.kill()
            await proc.wait()
        print(f"arecord exited ({proc.returncode}), restarting", flush=True)
        await asyncio.sleep(1)


async def handler(ws):
    # DSCP EF ("voice"): Wi-Fi WMM puts these packets in the voice queue, ahead of bulk traffic
    # like the PWA download. Only effective when the client connects here directly (:8082), not via nginx.
    sock = ws.transport.get_extra_info("socket")
    sock.setsockopt(socket.IPPROTO_IP, socket.IP_TOS, 0xB8)
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_PRIORITY, 6)
    clients.add(ws)
    print(f"client connected ({len(clients)})", flush=True)
    try:
        await ws.wait_closed()
    finally:
        clients.discard(ws)
        print(f"client gone ({len(clients)})", flush=True)


async def main():
    async with websockets.serve(handler, "0.0.0.0", 8082, compression=None):
        await capture()


asyncio.run(main())
