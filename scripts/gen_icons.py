#!/usr/bin/env python3
"""Round 19 · 由授予的 molisync-icon-v3-1024.png 生成鸿蒙分层图标与各尺寸资源（无第三方素材）。

源图：1024x1024 RGB，白底 + 蓝青茉莉花 + 同步箭头。
产出：
  AppScope/resources/base/media/{background,foreground}.png  1024x1024 分层图标（App 图标）
  entry/src/main/resources/base/media/{background,foreground}.png  同上（模块内一致副本）
  entry/src/main/resources/base/media/startIcon.png           256x256 启动页图标（合成图，白底）
  entry/src/main/resources/base/media/app_icon.png            256x256 关于页图标（合成图）
  entry/src/main/resources/base/media/app_icon_<N>.png        48/72/96/128/192/512 各尺寸（合成图）
  docs/icon-assets/icon-<N>.png                               同尺寸预览副本（供上架/核对）

规范（HarmonyOS 应用图标）：
  - 分层图标 1024x1024、正方形、PNG、不加圆角（系统遮罩）。
  - 背景为纯白不透明（color type 2 RGB，无 alpha）；前景为透明底 PNG（RGBA）。
  - 前景主体来自源图原始构图（不拉伸、不裁切、不加内边距），四周留白与原图一致。
"""
import struct, zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SRC = ROOT / 'molisync-icon-v3-1024.png'
APP_MEDIA = ROOT / 'AppScope/resources/base/media'
ENTRY_MEDIA = ROOT / 'entry/src/main/resources/base/media'
DOCS_ASSETS = ROOT / 'docs/icon-assets'


def read_png(path):
    """Minimal PNG reader: 8-bit RGB/RGBA, non-interlaced."""
    data = Path(path).read_bytes()
    assert data[:8] == b'\x89PNG\r\n\x1a\n', 'not a PNG: %s' % path
    pos, idat = 8, b''
    w = h = bd = ct = None
    while pos < len(data):
        ln = struct.unpack('>I', data[pos:pos + 4])[0]
        tag = data[pos + 4:pos + 8]
        body = data[pos + 8:pos + 8 + ln]
        pos += 12 + ln
        if tag == b'IHDR':
            w, h, bd, ct, comp, filt, inter = struct.unpack('>IIBBBBB', body)
            assert bd == 8 and inter == 0 and ct in (2, 6), 'unsupported PNG format'
        elif tag == b'IDAT':
            idat += body
        elif tag == b'IEND':
            break
    bpp = 3 if ct == 2 else 4
    raw = zlib.decompress(idat)
    stride = w * bpp
    rows, prev, p = [], bytearray(stride), 0
    for _ in range(h):
        f = raw[p]
        p += 1
        line = bytearray(raw[p:p + stride])
        p += stride
        if f == 1:
            for i in range(bpp, stride):
                line[i] = (line[i] + line[i - bpp]) & 255
        elif f == 2:
            for i in range(stride):
                line[i] = (line[i] + prev[i]) & 255
        elif f == 3:
            for i in range(stride):
                left = line[i - bpp] if i >= bpp else 0
                line[i] = (line[i] + ((left + prev[i]) >> 1)) & 255
        elif f == 4:
            for i in range(stride):
                a = line[i - bpp] if i >= bpp else 0
                b = prev[i]
                c = prev[i - bpp] if i >= bpp else 0
                pp = a + b - c
                pa, pb, pc = abs(pp - a), abs(pp - b), abs(pp - c)
                pr = a if (pa <= pb and pa <= pc) else (b if pb <= pc else c)
                line[i] = (line[i] + pr) & 255
        rows.append(bytes(line))
        prev = line
    return w, h, bpp, rows


def write_png(path, w, h, rows, color_type):
    """rows: list of bytes (each already w*bpp). color_type 2=RGB, 6=RGBA."""
    raw = bytearray()
    for r in rows:
        raw.append(0)
        raw.extend(r)

    def chunk(tag, body):
        return (struct.pack('>I', len(body)) + tag + body
                + struct.pack('>I', zlib.crc32(tag + body) & 0xffffffff))

    png = (b'\x89PNG\r\n\x1a\n'
           + chunk(b'IHDR', struct.pack('>IIBBBBB', w, h, 8, color_type, 0, 0, 0))
           + chunk(b'IDAT', zlib.compress(bytes(raw), 9))
           + chunk(b'IEND', b''))
    Path(path).parent.mkdir(parents=True, exist_ok=True)
    Path(path).write_bytes(png)


def extract_foreground(w, h, rows):
    """把白底源图拆成透明底前景 RGBA。

    source 是抗锯齿后的「前景 F 合成到白底」：C = a*F + (1-a)*255。
    取 a = 1 - min(r,g,b)/255（素材主体是蓝/青，最小通道为 0；边缘半透明处 min 升高），
    再反预乘 F = (C - (1-a)*255)/a，避免半透明边缘发黑（无黑边）。
    """
    out = []
    for y in range(h):
        src = rows[y]
        dst = bytearray(w * 4)
        for x in range(w):
            r, g, b = src[x * 3], src[x * 3 + 1], src[x * 3 + 2]
            a = (255 - min(r, g, b)) / 255.0
            if a < 0.04:
                continue  # fully transparent (white background; ignore faint scan noise)
            if a >= 0.98:
                fr, fg, fb = r, g, b
            else:
                k = (1.0 - a) * 255.0
                fr = int(round(max(0.0, min(255.0, (r - k) / a))))
                fg = int(round(max(0.0, min(255.0, (g - k) / a))))
                fb = int(round(max(0.0, min(255.0, (b - k) / a))))
            i = x * 4
            dst[i] = fr
            dst[i + 1] = fg
            dst[i + 2] = fb
            dst[i + 3] = int(round(a * 255))
        out.append(bytes(dst))
    return out


def weights(src_len, dst_len):
    """Area-average resampling weights: for each dst index -> [(src_idx, weight)]."""
    scale = src_len / dst_len
    table = []
    for i in range(dst_len):
        lo = i * scale
        hi = (i + 1) * scale
        row = []
        s = int(lo)
        while s < hi and s < src_len:
            wgt = min(hi, s + 1.0) - max(lo, float(s))
            if wgt > 0:
                row.append((s, wgt))
            s += 1
        total = sum(wgt for _, wgt in row)
        table.append([(idx, wgt / total) for idx, wgt in row])
    return table


def resample_rgb(rows, sw, sh, tw, th):
    """Exact area-average downsample of an opaque RGB image."""
    xw = weights(sw, tw)
    yw = weights(sh, th)
    out = []
    for ty in range(th):
        acc_r = [0.0] * tw
        acc_g = [0.0] * tw
        acc_b = [0.0] * tw
        for sy, wy in yw[ty]:
            src = rows[sy]
            for tx in range(tw):
                r = g = b = 0.0
                for sx, wx in xw[tx]:
                    j = sx * 3
                    r += src[j] * wx
                    g += src[j + 1] * wx
                    b += src[j + 2] * wx
                acc_r[tx] += r * wy
                acc_g[tx] += g * wy
                acc_b[tx] += b * wy
        line = bytearray(tw * 3)
        for tx in range(tw):
            line[tx * 3] = int(round(acc_r[tx]))
            line[tx * 3 + 1] = int(round(acc_g[tx]))
            line[tx * 3 + 2] = int(round(acc_b[tx]))
        out.append(bytes(line))
    return out


def main():
    w, h, bpp, rows = read_png(SRC)
    assert (w, h) == (1024, 1024) and bpp == 3, 'source must be 1024x1024 opaque RGB'

    # --- layered icon ---
    bg_rows = [b'\xff\xff\xff' * w for _ in range(h)]           # 纯白不透明（RGB，无 alpha）
    fg_rows = extract_foreground(w, h, rows)                      # 透明底 RGBA

    for media in (APP_MEDIA, ENTRY_MEDIA):
        write_png(media / 'background.png', w, h, bg_rows, 2)
        write_png(media / 'foreground.png', w, h, fg_rows, 6)

    # --- composed / single-layer sizes from the source (no stretch, area average) ---
    sizes = [512, 256, 192, 128, 96, 72, 48]
    for s in sizes:
        small = resample_rgb(rows, w, h, s, s)
        write_png(DOCS_ASSETS / ('icon-%d.png' % s), s, s, small, 2)
        if s == 256:
            write_png(ENTRY_MEDIA / 'startIcon.png', s, s, small, 2)
            write_png(ENTRY_MEDIA / 'app_icon.png', s, s, small, 2)
        elif s in (48, 72, 96, 128, 192, 512):
            write_png(ENTRY_MEDIA / ('app_icon_%d.png' % s), s, s, small, 2)

    print('icons written: layered 1024 foreground/background + startIcon/app_icon 256 + sizes',
          ', '.join(str(s) for s in sizes))


if __name__ == '__main__':
    main()
