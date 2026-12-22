#!/usr/bin/env python3
"""Generate the Argon app icon (1024x1024 PNG, no alpha).

Periodic-table tile style: atomic number 18, symbol Ar, name Argon,
atomic mass 39.948. Clean deep-blue tile, white line work, no garish
colors. Pure Python standard library (stroke glyphs + PNG encoder).
"""
import math, struct, sys, zlib

S = 1024
px = bytearray(S * S * 3)

def blend(x, y, rgb, a=1.0):
    if 0 <= x < S and 0 <= y < S:
        i = (y * S + x) * 3
        if a >= 1.0:
            px[i], px[i+1], px[i+2] = rgb
        else:
            px[i] = int(px[i]*(1-a) + rgb[0]*a)
            px[i+1] = int(px[i+1]*(1-a) + rgb[1]*a)
            px[i+2] = int(px[i+2]*(1-a) + rgb[2]*a)

def lerp(c1, c2, t):
    return tuple(int(c1[k] + (c2[k]-c1[k])*t) for k in range(3))

# background: deep slate-blue diagonal, subtle top-left light
for y in range(S):
    for x in range(S):
        t = (x*0.4 + y*0.6)/S
        rgb = lerp((16, 34, 64), (24, 84, 150), t)
        d = math.hypot(x-260, y-200)/S
        rgb = lerp(rgb, (120, 180, 255), max(0.0, 1-d*1.7)*0.18)
        blend(x, y, rgb)

# tile: rounded rect inset, translucent fill + white border
def rounded_sd(x, y, x0, y0, x1, y1, r):
    cx = min(max(x, x0+r), x1-r); cy = min(max(y, y0+r), y1-r)
    return math.hypot(x-cx, y-cy) - r if (x < x0+r or x > x1-r or y < y0+r or y > y1-r) else -min(x-x0, x1-x, y-y0, y1-y)

for y in range(S):
    for x in range(S):
        d = rounded_sd(x, y, 84, 84, 940, 940, 120)
        if d < 0:
            blend(x, y, (255, 255, 255), 0.07)
        if -7 <= d <= 0:
            blend(x, y, (255, 255, 255), 0.92)

# ---- stroke glyphs (unit box, y down) ----
def circle(cx, cy, rx, ry):
    return [(cx+rx*math.cos(a), cy+ry*math.sin(a)) for a in [i*math.pi/24 for i in range(49)]]

GLYPH = {
 'A': [[(0,1),(.5,0),(1,1)], [(.24,.64),(.76,.64)]],
 'r': [[(.20,.34),(.20,1)], [(.20+.30*(1+__import__("math").cos(a)), .58-.24*__import__("math").sin(a)) for a in [3.14159-i*0.39 for i in range(9)]]],
 '1': [[(.28,.28),(.56,0),(.56,1)], [(.24,1),(.88,1)]],
 '8': [circle(.5,.26,.30,.26), circle(.5,.72,.36,.28)],
 '3': [[(.18,.12),(.55,0),(.82,.18),(.78,.42),(.5,.5)], [(.5,.5),(.8,.58),(.84,.82),(.55,1),(.16,.88)]],
 '9': [circle(.5,.30,.34,.30), [(.84,.30),(.82,.72),(.6,.98),(.24,1)]],
 '4': [[(.68,1),(.68,0),(.08,.68),(1,.68)]],
 '.': [[(.5,.96),(.5,1)]],
 'g': [circle(.48,.52,.34,.30), [(.82,.24),(.82,.86),(.62,1.08),(.3,1.1),(.14,.96)]],
 'o': [circle(.5,.62,.36,.38)],
 'n': [[(.16,1),(.16,.34)], [(.16,.58),(.36,.34),(.66,.34),(.84,.58),(.84,1)]],
}

def draw_line(p, q, w, rgb, a=1.0):
    steps = max(2, int(math.hypot(q[0]-p[0], q[1]-p[1]) * 2))
    r = w/2
    for i in range(steps+1):
        cx = p[0] + (q[0]-p[0])*i/steps; cy = p[1] + (q[1]-p[1])*i/steps
        for yy in range(int(cy-r-1), int(cy+r+2)):
            for xx in range(int(cx-r-1), int(cx+r+2)):
                d = math.hypot(xx-cx, yy-cy)
                if d <= r:
                    blend(xx, yy, rgb, a*min(1.0, (r-d+0.7)))

def draw_text(text, x, y, size, w, rgb=(255,255,255), a=1.0, tracking=0.62):
    cx = x
    for ch in text:
        if ch == ' ':
            cx += size*0.4; continue
        for stroke in GLYPH[ch]:
            pts = [(cx+px_*size*0.82, y+py_*size) for px_, py_ in stroke]
            for p, q in zip(pts, pts[1:]):
                draw_line(p, q, w, rgb, a)
        cx += size*tracking
    return cx - x

# atomic number top-left
draw_text("18", 150, 150, 104, 17)
# symbol Ar centered large
draw_text("Ar", 262, 268, 350, 42)
# name + atomic mass
w_name = 5*92*0.62
draw_text("Argon", (S-w_name)/2 + 8, 716, 88, 14, a=0.95)
w_mass = 6*54*0.62
draw_text("39.948", (S-w_mass)/2 + 6, 830, 50, 8, a=0.72)

def chunk(tag, data):
    return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag+data) & 0xFFFFFFFF)

raw = bytearray()
for y in range(S):
    raw.append(0); raw.extend(px[y*S*3:(y+1)*S*3])
png = (b"\x89PNG\r\n\x1a\n"
       + chunk(b"IHDR", struct.pack(">IIBBBBB", S, S, 8, 2, 0, 0, 0))
       + chunk(b"IDAT", zlib.compress(bytes(raw), 9))
       + chunk(b"IEND", b""))
out = sys.argv[1] if len(sys.argv) > 1 else "AppIcon-1024.png"
open(out, "wb").write(png)
print(f"wrote {out} ({len(png)} bytes)")
