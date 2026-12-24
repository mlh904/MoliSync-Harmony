#!/usr/bin/env python3
"""Generate original MoliSync app icon PNGs (no third-party assets)."""
import math, struct, zlib
from pathlib import Path

def png_bytes(width, height, pixels):
    # pixels: list of rows, each row list of (r,g,b,a)
    raw = bytearray()
    for row in pixels:
        raw.append(0)
        for r, g, b, a in row:
            raw.extend((r, g, b, a))
    def chunk(tag, data):
        c = struct.pack('>I', len(data)) + tag + data
        return c + struct.pack('>I', zlib.crc32(tag + data) & 0xffffffff)
    return (b'\x89PNG\r\n\x1a\n'
            + chunk(b'IHDR', struct.pack('>IIBBBBB', width, height, 8, 6, 0, 0, 0))
            + chunk(b'IDAT', zlib.compress(bytes(raw), 9))
            + chunk(b'IEND', b''))

def blend(bottom, top, alpha):
    return tuple(int(round(top[i] * alpha + bottom[i] * (1 - alpha))) for i in range(3)) + (255,)

def in_triangle(px, py, a, b, c):
    def sign(p1, p2, p3):
        return (p1[0]-p3[0])*(p2[1]-p3[1]) - (p2[0]-p3[0])*(p1[1]-p3[1])
    d1 = sign((px,py), a, b); d2 = sign((px,py), b, c); d3 = sign((px,py), c, a)
    neg = (d1 < 0) or (d2 < 0) or (d3 < 0)
    pos = (d1 > 0) or (d2 > 0) or (d3 > 0)
    return not (neg and pos)

def icon(size, with_bg=True, rounded=True):
    rows = []
    cx = cy = (size - 1) / 2.0
    R = size * 0.285
    T = size * 0.070
    # two arc ranges (degrees, 0 = +x, counter-clockwise math but image y down so mirror is fine)
    arcs = [(-150, -30), (30, 150)]
    for y in range(size):
        row = []
        for x in range(size):
            r, g, b, a = 0, 0, 0, 0
            if with_bg:
                # diagonal gradient
                t = (x + y) / (2.0 * (size - 1))
                r = int(30 + (110 - 30) * t); g = int(112 + (214 - 112) * t); b = int(94 + (184 - 94) * t)
                a = 255
                if rounded:
                    # rounded square mask (corner radius 22%)
                    rad = size * 0.22
                    dx = max(0.0, abs(x - cx) - (cx - rad)); dy = max(0.0, abs(y - cy) - (cy - rad))
                    if math.hypot(dx, dy) > rad:
                        row.append((0, 0, 0, 0)); continue
            # sync glyph: two arcs + arrowheads
            dx = x - cx; dy = y - cy
            dist = math.hypot(dx, dy)
            ang = math.degrees(math.atan2(dy, dx))
            hit = False
            if abs(dist - R) <= T / 2:
                for lo, hi in arcs:
                    if lo <= ang <= hi: hit = True
            # arrowheads at arc ends: build triangles from tangent direction
            for (lo, hi, end_ang, forward) in [(-150, -30, -30, True), (30, 150, 150, True)]:
                ea = math.radians(end_ang)
                ex = cx + R * math.cos(ea); ey = cy + R * math.sin(ea)
                # tangent direction (increasing angle)
                tx = -math.sin(ea); ty = math.cos(ea)
                # normal
                nx = math.cos(ea); ny = math.sin(ea)
                s = size * 0.050
                tip = (ex + tx * s * 1.7, ey + ty * s * 1.7)
                p1 = (ex + nx * s * 1.25 - tx * s * 0.2, ey + ny * s * 1.25 - ty * s * 0.2)
                p2 = (ex - nx * s * 1.25 - tx * s * 0.2, ey - ny * s * 1.25 - ty * s * 0.2)
                if in_triangle(x, y, tip, p1, p2): hit = True
            if hit:
                if with_bg:
                    row.append(blend((r, g, b), (255, 255, 255), 0.96))
                else:
                    row.append((255, 255, 255, 255))
            else:
                if with_bg: row.append((r, g, b, 255))
                else: row.append((0, 0, 0, 0))
        rows.append(row)
    return png_bytes(size, size, rows)

root = Path(__file__).resolve().parent.parent
app_media = root / 'AppScope/resources/base/media'
entry_media = root / 'entry/src/main/resources/base/media'
for d in (app_media, entry_media): d.mkdir(parents=True, exist_ok=True)
(app_media / 'background.png').write_bytes(icon(512, True, False))
(app_media / 'foreground.png').write_bytes(icon(512, False, False))
(entry_media / 'background.png').write_bytes(icon(512, True, False))
(entry_media / 'foreground.png').write_bytes(icon(512, False, False))
(entry_media / 'startIcon.png').write_bytes(icon(256, True, True))
print('icons written')
