#!/usr/bin/env python3
"""Generate the 流光瀏覽器 app icon (1024x1024 PNG, no alpha).

Pure Python standard library only (zlib + struct for the PNG encoder).
Original artwork drawn procedurally: aurora gradient sky, a translucent
glass orb with a flowing light wave through it, and sparkles.
No official / third-party assets are used.

Usage: python3 tools/make_icon.py [output.png]   (default: AppIcon-1024.png)
"""
import math
import struct
import sys
import zlib

S = 1024
px = bytearray(S * S * 3)


def blend(x, y, rgb, a=1.0):
    if 0 <= x < S and 0 <= y < S:
        i = (y * S + x) * 3
        if a >= 1.0:
            px[i], px[i + 1], px[i + 2] = rgb
        else:
            px[i] = int(px[i] * (1 - a) + rgb[0] * a)
            px[i + 1] = int(px[i + 1] * (1 - a) + rgb[1] * a)
            px[i + 2] = int(px[i + 2] * (1 - a) + rgb[2] * a)


def lerp(c1, c2, t):
    return tuple(int(c1[k] + (c2[k] - c1[k]) * t) for k in range(3))


# ---- background: diagonal aurora gradient ---------------------------------
stops = [
    (0.0, (86, 128, 255)),    # blue
    (0.35, (140, 110, 255)),  # violet
    (0.65, (235, 120, 220)),  # pink
    (1.0, (255, 170, 130)),   # peach
]
for y in range(S):
    for x in range(S):
        t = (x * 0.55 + y * 0.45) / S
        for i in range(len(stops) - 1):
            t0, c0 = stops[i]
            t1, c1 = stops[i + 1]
            if t0 <= t <= t1:
                rgb = lerp(c0, c1, (t - t0) / (t1 - t0))
                break
        else:
            rgb = stops[-1][1]
        # soft radial light from top-left
        d = math.hypot(x - 300, y - 240) / S
        glow = max(0.0, 1.0 - d * 1.6) * 0.35
        rgb = lerp(rgb, (255, 255, 255), glow)
        blend(x, y, rgb)

# ---- flowing light ribbons behind the orb ---------------------------------
for ribbon, (base_y, amp, phase, color, alpha) in enumerate([
    (640, 90, 0.0, (255, 255, 255), 0.20),
    (700, 110, 1.4, (160, 240, 255), 0.22),
    (580, 70, 2.8, (255, 200, 240), 0.18),
]):
    for x in range(S):
        cy = base_y + math.sin(x / S * math.pi * 2.2 + phase) * amp
        for dy in range(-26, 27):
            falloff = 1.0 - abs(dy) / 26.0
            blend(x, int(cy + dy), color, alpha * falloff)

# ---- glass orb -------------------------------------------------------------
cx, cy, r = 512, 470, 300
for y in range(cy - r, cy + r):
    for x in range(cx - r, cx + r):
        d = math.hypot(x - cx, y - cy)
        if d > r:
            continue
        nx, ny = (x - cx) / r, (y - cy) / r
        # fresnel-ish rim light
        rim = max(0.0, (d / r - 0.72) / 0.28) ** 2
        # top-left specular
        spec = max(0.0, 1.0 - math.hypot(nx + 0.42, ny + 0.48) * 1.9) ** 2
        # inner wave band flowing through the orb
        wave_y = 0.18 + math.sin(nx * 3.4) * 0.13
        wave = max(0.0, 1.0 - abs(ny - wave_y) * 4.2) ** 2
        alpha = 0.16 + rim * 0.55 + spec * 0.75 + wave * 0.5
        color = lerp((200, 225, 255), (255, 255, 255), min(1.0, spec + rim))
        if wave > 0.25:
            color = lerp(color, (140, 240, 255), wave * 0.7)
        blend(x, y, color, min(1.0, alpha))

# orb outline
for deg in range(0, 3600):
    a = math.radians(deg / 10.0)
    for rr in (r - 3, r - 2, r - 1, r):
        blend(int(cx + math.cos(a) * rr), int(cy + math.sin(a) * rr),
              (255, 255, 255), 0.65)

# ---- sparkles ---------------------------------------------------------------
def sparkle(sx, sy, size, alpha=0.95):
    for dy in range(-size, size + 1):
        for dx in range(-size, size + 1):
            # four-point star: narrow along diagonals
            d = max(abs(dx), abs(dy)) + min(abs(dx), abs(dy)) * 2.6
            if d <= size:
                blend(sx + dx, sy + dy, (255, 255, 255),
                      alpha * (1.0 - d / size) ** 1.4)


sparkle(770, 250, 64)
sparkle(250, 720, 46, 0.85)
sparkle(820, 760, 34, 0.8)
sparkle(210, 300, 28, 0.75)

# ---- write PNG ---------------------------------------------------------------
def chunk(tag, data):
    return (struct.pack(">I", len(data)) + tag + data
            + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF))


raw = bytearray()
for y in range(S):
    raw.append(0)
    raw.extend(px[y * S * 3:(y + 1) * S * 3])

png = (b"\x89PNG\r\n\x1a\n"
       + chunk(b"IHDR", struct.pack(">IIBBBBB", S, S, 8, 2, 0, 0, 0))
       + chunk(b"IDAT", zlib.compress(bytes(raw), 9))
       + chunk(b"IEND", b""))

out = sys.argv[1] if len(sys.argv) > 1 else "AppIcon-1024.png"
with open(out, "wb") as f:
    f.write(png)
print(f"wrote {out} ({len(png)} bytes)")
