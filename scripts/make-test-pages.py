#!/usr/bin/env python3
"""Makes Sample/targets/aura-test-pages.pdf: printable test pages for the CZUR Aura (overhead camera scanner), and
Sample/targets/targets.json with the position of every printed feature in millimetres (origin: top-left corner of
the sheet, y downwards), so scans can be measured instead of judged by eye.

Run:  uv run --with pymupdf --with segno python -I scripts/make-test-pages.py

Pages (A4; T5 is A4 landscape). Every page has a QR code "AURA-T<n>-v1" top right plus its id in text, a 100 mm
check line (print scaling) and a 10 mm inset frame with corner crosshairs.
  T1 Flat field:    rulers, Siemens stars at centre and four corners (focus across the field), line pairs,
                    gray ramp, OCR text 6-12 pt (English, German).
  T2 Dot grid:      5 mm dots, large every 25 mm, an orientation ring: lens distortion and perspective when flat;
                    flattening ground truth when bent or put into a book.
  T3/T4 Book pages: left and right page of a "book": text lines with known baselines, 10 mm ticks in the outer
                    margin, a short dot row by the gutter. Put them into a real book (or tape them onto its pages).
  T5 Spread:        A4 landscape, two A5 pages with page numbers 1 and 2 and a dashed gutter: fold to simulate
                    a book for page splitting.
  T6 Finger zones:  outlined zones in the side margins where the fingers (with cots) hold the page, with text and
                    rules running right up to them: finger removal must not erase them.
  T7 Color/exposure: 21-step gray ramp, color and skin-tone patches, large black and white areas, text on tints.
"""
import json
import math
import os

import pymupdf
import segno

MM = 72 / 25.4
OUT = "Sample/targets"
VERSION = "v1"
BLACK = (0, 0, 0)

TEXT_EN = [
    "The quick brown fox jumps over the lazy dog. Pack my box with five dozen liquor jugs.",
    "Scanning a book means a curved page, a gutter in the middle and fingers holding it open.",
    "Sphinx of black quartz, judge my vow. How vexingly quick daft zebras jump! 0123456789",
    "Flattening is good when these lines come out straight and evenly spaced from top to bottom.",
    "Illumination 1,234.56 m; ratio 3.14159 / 2.71828; ISBN 978-3-16-148410-0 (approx.).",
]
TEXT_DE = [
    "Zwölf Boxkämpfer jagen Viktor quer über den großen Sylter Deich. Äpfel, Öl, Übermut.",
    "Größere Prüfungen für Müller & Söhne: Straße, Maß, Fuß, schön, Bäcker, über, Löwe, Ärger.",
    "Kleingedrucktes muss lesbar bleiben: Käse, Würstchen, Gemüse; Preis 12,50 EUR inkl. 19 % MwSt.",
]


def mm(v):
    return v * MM


def line(page, x1, y1, x2, y2, w=0.25, color=BLACK, dashes=None):
    page.draw_line((mm(x1), mm(y1)), (mm(x2), mm(y2)), width=w, color=color, dashes=dashes)


def rect(page, x, y, w, h, fill=None, color=BLACK, width=0.2):
    page.draw_rect((mm(x), mm(y), mm(x + w), mm(y + h)), fill=fill, color=color, width=width)


def text(page, x, y, s, size=8, bold=False, color=BLACK):
    """`y` is the baseline in mm."""
    page.insert_text((mm(x), mm(y)), s, fontsize=size, fontname="hebo" if bold else "helv", color=color)


def text_width(s, size, bold=False):
    return pymupdf.get_text_length(s, fontname="hebo" if bold else "helv", fontsize=size) / MM


def qr(page, x, y, size, data):
    """QR code as vector squares (no raster), size in mm including a 2-module quiet zone."""
    q = segno.make(data, error="h", micro=False)
    rows = list(q.matrix)
    n = len(rows) + 4
    m = size / n
    for r, row in enumerate(rows):
        for c, v in enumerate(row):
            if v:
                rect(page, x + (c + 2) * m, y + (r + 2) * m, m, m, fill=BLACK, color=None)
    return {"x": x, "y": y, "size": size, "data": data, "modules": len(rows)}


def common(page, t, pid, title, W, H, check_y=None):
    """Header, frame, corner crosshairs, QR id, 100 mm check line."""
    t.update({"id": pid, "title": title, "page_mm": [W, H]})
    text(page, 12, 7.5, f"Aura test page {pid} ({VERSION}): {title}. Print at 100 % (actual size, no 'fit to page').", 6.5)
    rect(page, 10, 10, W - 20, H - 20, width=0.3)
    t["frame_mm"] = [10, 10, W - 10, H - 10]
    marks = {"tl": (17, 17), "tr": (W - 17, 17), "bl": (17, H - 17), "br": (W - 17, H - 17)}
    for (x, y) in marks.values():
        line(page, x - 4, y, x + 4, y)
        line(page, x, y - 4, x, y + 4)
        page.draw_circle((mm(x), mm(y)), mm(2.5), width=0.25, color=BLACK)
    t["crosshairs_mm"] = marks
    t["qr"] = qr(page, W - 46, 12, 18, f"AURA-{pid}-{VERSION}")
    text(page, W - 46, 34, f"{pid}", 14, bold=True)
    cy = check_y if check_y is not None else H - 14
    x0 = (W - 100) / 2
    line(page, x0, cy, x0 + 100, cy, 0.35)
    line(page, x0, cy - 2, x0, cy + 2, 0.35)
    line(page, x0 + 100, cy - 2, x0 + 100, cy + 2, 0.35)
    text(page, x0 + 102, cy + 1, "100 mm", 5.5)
    t["check_line_mm"] = {"y": cy, "x_from": x0, "x_to": x0 + 100}


def ruler_h(page, x0, y0, length, labels=True):
    for i in range(int(length) + 1):
        L = 4 if i % 10 == 0 else 2.5 if i % 5 == 0 else 1.5
        line(page, x0 + i, y0, x0 + i, y0 + L, 0.2)
        if labels and i % 10 == 0:
            text(page, x0 + i - 1.5, y0 + 7.5, str(i), 5)
    line(page, x0, y0, x0 + length, y0, 0.2)
    return {"x": x0, "y": y0, "length": length, "axis": "h"}


def ruler_v(page, x0, y0, length, labels=True):
    for j in range(int(length) + 1):
        L = 4 if j % 10 == 0 else 2.5 if j % 5 == 0 else 1.5
        line(page, x0, y0 + j, x0 + L, y0 + j, 0.2)
        if labels and j % 20 == 0:
            text(page, x0 + 5.5, y0 + j + 1.5, str(j), 5)
    line(page, x0, y0, x0, y0 + length, 0.2)
    return {"x": x0, "y": y0, "length": length, "axis": "v"}


def siemens_star(page, cx, cy, r, spokes=36):
    shape = page.new_shape()
    for k in range(0, spokes, 2):
        a0 = 2 * math.pi * k / spokes
        a1 = 2 * math.pi * (k + 1) / spokes
        p0 = (mm(cx), mm(cy))
        p1 = (mm(cx + r * math.cos(a0)), mm(cy + r * math.sin(a0)))
        p2 = (mm(cx + r * math.cos(a1)), mm(cy + r * math.sin(a1)))
        shape.draw_polyline([p0, p1, p2, p0])
    shape.finish(color=None, fill=BLACK, closePath=True)
    shape.commit()
    page.draw_circle((mm(cx), mm(cy)), mm(r), width=0.2, color=BLACK)
    return {"cx": cx, "cy": cy, "r": r, "spokes": spokes}


def line_pairs(page, x, y):
    out = []
    for wlin in (0.10, 0.15, 0.20, 0.30, 0.50):
        for k in range(6):
            rect(page, x, y + k * 2 * wlin, 10, wlin, fill=BLACK, color=None)
            rect(page, x + 12 + k * 2 * wlin, y, wlin, 10, fill=BLACK, color=None)
        text(page, x, y + 14, f"{wlin}", 5)
        out.append({"width_mm": wlin, "x": x, "y": y})
        x += 28
    return out


def gray_ramp(page, x, y, steps, w, h, label=True):
    out = []
    for k in range(steps):
        pct = round(100 * k / (steps - 1))
        g = 1 - pct / 100
        rect(page, x + k * w, y, w, h, fill=(g, g, g), width=0.15)
        if label and (steps <= 11 or k % 2 == 0):
            text(page, x + k * w + 1, y + h + 4, str(pct), 4.5)
        out.append({"percent_black": pct, "x": x + k * w, "y": y, "w": w, "h": h})
    return out


def text_lines(page, x, y, lines, size, gap, maxw):
    """Writes lines (wrapped at maxw mm); returns placed lines with baselines."""
    placed = []
    for s in lines:
        words, cur = s.split(" "), ""
        for wd in words:
            trial = (cur + " " + wd).strip()
            if text_width(trial, size) > maxw and cur:
                text(page, x, y, cur, size)
                placed.append({"text": cur, "x": x, "baseline": round(y, 3), "pt": size})
                y += gap
                cur = wd
            else:
                cur = trial
        if cur:
            text(page, x, y, cur, size)
            placed.append({"text": cur, "x": x, "baseline": round(y, 3), "pt": size})
            y += gap
    return placed, y


# ---------------------------------------------------------------------------------------------------------------

def t1_flat_field(doc, targets):
    W, H = 210, 297
    page = doc.new_page(width=mm(W), height=mm(H))
    t = {}
    common(page, t, "T1", "flat field: scale, focus, gray, OCR", W, H)
    t["ruler_h"] = ruler_h(page, 25, 40, 150)
    t["ruler_v"] = ruler_v(page, 14, 50, 200)
    stars = []
    for (cx, cy) in ((105, 148), (40, 72), (170, 72), (40, 266), (170, 266)):
        stars.append(siemens_star(page, cx, cy, 11 if cy > 200 else 12))
    t["siemens_stars"] = stars
    text(page, 25, 99, "Siemens stars: centre and corners. Equal sharpness everywhere = focus and lens are fine.", 5.5)
    t["line_pairs"] = line_pairs(page, 30, 108)
    text(page, 30, 106, "Line pairs (line width = gap, mm)", 5.5)
    t["gray_ramp"] = gray_ramp(page, 60, 165, 11, 8, 8)
    text(page, 60, 163, "Gray ramp (% black)", 5.5)
    y = 186
    blocks = []
    for size in (12, 10, 8, 6):
        placed, y = text_lines(page, 25, y, [TEXT_EN[0], TEXT_DE[0]], size, size * 0.45 + 1.6, 160)
        blocks += placed
        y += 2.5
    assert y < 252, f"T1 text runs into the lower stars (ends at {y:.1f} mm)"
    t["text_lines"] = blocks
    targets["T1"] = t


def t2_dot_grid(doc, targets):
    W, H = 210, 297
    page = doc.new_page(width=mm(W), height=mm(H))
    t = {}
    common(page, t, "T2", "dot grid 5 mm (distortion, flattening)", W, H)
    x0, y0, x1, y1 = 20, 40, 190, 275
    dots = 0
    for i in range(int((x1 - x0) / 5) + 1):
        for j in range(int((y1 - y0) / 5) + 1):
            x, y = x0 + i * 5, y0 + j * 5
            big = (i % 5 == 0) and (j % 5 == 0)
            page.draw_circle((mm(x), mm(y)), mm(0.9 if big else 0.45), color=None, fill=BLACK)
            dots += 1
    # orientation ring around the dot at grid (2, 2) (only one on the page)
    page.draw_circle((mm(x0 + 10), mm(y0 + 10)), mm(2.2), width=0.4, color=BLACK)
    t["dot_grid"] = {"x0": x0, "y0": y0, "pitch": 5, "cols": int((x1 - x0) / 5) + 1, "rows": int((y1 - y0) / 5) + 1,
                     "big_every": 5, "small_r": 0.45, "big_r": 0.9, "ring_at": [x0 + 10, y0 + 10], "count": dots}
    text(page, 20, 36, "Flat: measures lens distortion and perspective. Bent or in a book: flattening must restore the grid.", 5.5)
    targets["T2"] = t


def book_page(doc, targets, pid, side):
    """side 'left' (gutter on the right) or 'right' (gutter on the left)."""
    W, H = 210, 297
    page = doc.new_page(width=mm(W), height=mm(H))
    t = {"side": side}
    common(page, t, pid, f"book page, {side} side (gutter {'right' if side == 'left' else 'left'})", W, H)
    gutter_x = W - 10 if side == "left" else 10
    outer_tick_x = 13 if side == "left" else W - 17
    ticks = []
    for y in range(40, 281, 10):
        line(page, outer_tick_x, y, outer_tick_x + 4, y, 0.3)
        ticks.append(y)
        if y % 50 == 0:
            text(page, outer_tick_x + (5 if side == "left" else -6), y + 1.2, str(y), 4.5)
    t["outer_ticks_mm"] = {"x": outer_tick_x, "y": ticks}
    # dot row by the gutter: the part of the page that curves most
    gx = W - 16 if side == "left" else 16
    gut = []
    for y in range(40, 281, 5):
        page.draw_circle((mm(gx), mm(y)), mm(0.5), color=None, fill=BLACK)
        gut.append(y)
    t["gutter_dots_mm"] = {"x": gx, "y": gut, "gutter_edge_x": gutter_x}
    x_text = 24 if side == "left" else 22
    corpus = TEXT_EN + TEXT_DE
    lines, k, y = [], 0, 44
    while y < 270:
        s = corpus[k % len(corpus)]
        k += 1
        placed, y = text_lines(page, x_text, y, [s], 10, 6.0, 164)
        lines += placed
    t["text_lines"] = lines
    text(page, W / 2 - 4, 282, "– " + ("12" if side == "left" else "13") + " –", 9)
    targets[pid] = t


def t5_spread(doc, targets):
    W, H = 297, 210
    page = doc.new_page(width=mm(W), height=mm(H))
    t = {}
    common(page, t, "T5", "spread of two A5 pages: fold at the dashed line", W, H, check_y=H - 14)
    gx = W / 2
    line(page, gx, 12, gx, H - 12, 0.4, dashes="[3 2] 0")
    t["gutter_x_mm"] = gx
    pages = []
    for n, x0 in ((1, 18), (2, gx + 10)):
        rect(page, x0 - 3, 38, 128 - 4, 150, width=0.2)
        placed, _ = text_lines(page, x0, 46, (TEXT_EN + TEXT_DE)[(n - 1) * 3:(n - 1) * 3 + 6], 9, 5.2, 112)
        text(page, x0 + 54, 183, str(n), 12, bold=True)
        pages.append({"number": n, "box_mm": [x0 - 3, 38, x0 + 121, 188], "text_lines": placed})
    t["pages"] = pages
    targets["T5"] = t


def t6_finger_zones(doc, targets):
    W, H = 210, 297
    page = doc.new_page(width=mm(W), height=mm(H))
    t = {}
    common(page, t, "T6", "finger zones: hold the page here (with the finger cots)", W, H)
    zones = []
    for (x, y) in ((12, 80), (12, 190), (W - 30, 80), (W - 30, 190)):
        rect(page, x, y, 18, 32, width=0.3, color=(0.4, 0.4, 0.4))
        text(page, x + 2, y + 17, "finger", 5.5, color=(0.4, 0.4, 0.4))
        zones.append({"x": x, "y": y, "w": 18, "h": 32})
    t["finger_zones_mm"] = zones
    # text and rules that run right up to the zones (must survive finger removal)
    lines, y = [], 44
    corpus = TEXT_EN + TEXT_DE
    k = 0
    while y < 272:
        placed, y = text_lines(page, 32, y, [corpus[k % len(corpus)]], 9, 5.5, 146)
        lines += placed
        k += 1
    t["text_lines"] = lines
    # Rules in the gaps between text lines, at the top and bottom edge of each zone pair.
    rules = []
    for target in (80, 112, 190, 222):
        b = min((ln["baseline"] for ln in lines), key=lambda v: abs(v - target))
        y = b + 2.4   # below the descenders, above the next line's capitals (line pitch 5.5 mm)
        line(page, 31, y, W - 31, y, 0.3)
        rules.append({"y": round(y, 3), "x_from": 31, "x_to": W - 31})
    t["rules_mm"] = rules
    targets["T6"] = t


def t7_color(doc, targets):
    W, H = 210, 297
    page = doc.new_page(width=mm(W), height=mm(H))
    t = {}
    common(page, t, "T7", "color and exposure (a black-and-white printer prints grays here)", W, H)
    text(page, 20, 42, "21-step gray ramp (% black)", 5.5)
    t["gray_ramp"] = gray_ramp(page, 20, 44, 21, 8, 12)
    colors = [("red", (1, 0, 0)), ("green", (0, 0.6, 0)), ("blue", (0, 0, 1)), ("cyan", (0, 1, 1)),
              ("magenta", (1, 0, 1)), ("yellow", (1, 1, 0)), ("orange", (1, 0.5, 0)), ("purple", (0.5, 0, 0.5)),
              ("skin light", (0.96, 0.80, 0.69)), ("skin mid", (0.87, 0.67, 0.53)),
              ("skin dark", (0.55, 0.38, 0.26)), ("cot beige", (0.93, 0.85, 0.72))]
    patches = []
    for i, (name, c) in enumerate(colors):
        x, y = 20 + (i % 6) * 29, 75 + (i // 6) * 34
        rect(page, x, y, 26, 24, fill=c, width=0.15)
        text(page, x, y + 28, name, 5.5)
        patches.append({"name": name, "rgb": c, "x": x, "y": y, "w": 26, "h": 24})
    t["color_patches"] = patches
    rect(page, 20, 150, 80, 50, fill=BLACK, color=None)
    text(page, 24, 178, "white text on black", 10, color=(1, 1, 1))
    rect(page, 110, 150, 80, 50, width=0.2)
    text(page, 114, 178, "empty white area (lamp evenness)", 7)
    t["black_area_mm"] = {"x": 20, "y": 150, "w": 80, "h": 50}
    t["white_area_mm"] = {"x": 110, "y": 150, "w": 80, "h": 50}
    tints = []
    for i, g in enumerate((0.95, 0.85, 0.75, 0.6)):
        y = 212 + i * 14
        rect(page, 20, y, 170, 11, fill=(g, g, g), color=None)
        text(page, 23, y + 7.5, f"Text on {round((1 - g) * 100)} % gray: Größe, Maß und Fuß bleiben lesbar. 0123456789", 9)
        tints.append({"percent_black": round((1 - g) * 100), "x": 20, "y": y, "w": 170, "h": 11})
    t["tints"] = tints
    targets["T7"] = t


def t8_a3_full_field(doc, targets):
    """A3 landscape: the whole scan area. Dot grid 10 mm, 3x3 Siemens stars, OCR text at three places, gray ramp in
    the centre, rulers, and 100 mm check lines in both directions (printers can scale x and y differently)."""
    W, H = 420, 297
    page = doc.new_page(width=mm(W), height=mm(H))
    t = {}
    common(page, t, "T8", "A3 full field: distortion, focus and light to the edges", W, H)
    # Second check line, vertical, at the right edge.
    vx, vy = W - 14, (H - 100) / 2
    line(page, vx, vy, vx, vy + 100, 0.35)
    line(page, vx - 2, vy, vx + 2, vy, 0.35)
    line(page, vx - 2, vy + 100, vx + 2, vy + 100, 0.35)
    text(page, vx - 9, vy - 2, "100 mm", 5.5)
    t["check_line_v_mm"] = {"x": vx, "y_from": vy, "y_to": vy + 100}
    # Second QR code bottom left: two codes give position and orientation of the sheet.
    t["qr_bottom_left"] = qr(page, 22, H - 40, 18, f"AURA-T8-{VERSION}-BL")
    t["ruler_h"] = ruler_h(page, 30, 40, 330)
    t["ruler_v"] = ruler_v(page, 14, 50, 200)

    keep_out = []   # rectangles (x0, y0, x1, y1) without dots
    stars = []
    for cy in (78, 150, 232):
        for cx in (65, 210, 355):
            stars.append(siemens_star(page, cx, cy, 14))
            keep_out.append((cx - 17, cy - 17, cx + 17, cy + 17))
    t["siemens_stars"] = stars

    blocks = []
    for (x, y, w) in ((92, 102, 92), (237, 102, 92), (125, 196, 170)):
        rect(page, x - 2, y - 6, w + 4, 30, fill=(1, 1, 1), color=None)
        placed, yend = text_lines(page, x, y, [TEXT_EN[0], TEXT_DE[0], TEXT_EN[2]], 8, 5.0, w)
        blocks += placed
        keep_out.append((x - 3, y - 7, x + w + 3, yend))
    t["text_lines"] = blocks

    t["gray_ramp"] = gray_ramp(page, 155, 172, 11, 10, 8)
    keep_out.append((153, 168, 267, 186))
    keep_out.append((W - 48, 10, W - 10, 38))      # QR top right
    keep_out.append((20, H - 42, 42, H - 20))      # QR bottom left

    x0, y0, x1, y1, pitch = 30, 50, 390, 270, 10
    dots = []
    for i in range(int((x1 - x0) / pitch) + 1):
        for j in range(int((y1 - y0) / pitch) + 1):
            x, y = x0 + i * pitch, y0 + j * pitch
            if any(a <= x <= c and b <= y <= d for (a, b, c, d) in keep_out):
                continue
            big = (x - x0) % 50 == 0 and (y - y0) % 50 == 0
            page.draw_circle((mm(x), mm(y)), mm(0.9 if big else 0.5), color=None, fill=BLACK)
            dots.append([x, y])
    t["dot_grid"] = {"x0": x0, "y0": y0, "pitch": pitch, "big_every_mm": 50, "small_r": 0.5, "big_r": 0.9,
                     "dots": dots, "note": "dots inside star, text, ramp and QR areas are left out"}
    targets["T8"] = t


def main():
    os.makedirs(OUT, exist_ok=True)
    doc = pymupdf.open()
    targets = {"version": VERSION, "units": "mm from the sheet's top-left corner, y down",
               "note": "Generated by scripts/make-test-pages.py; print at 100 %."}
    t1_flat_field(doc, targets)
    t2_dot_grid(doc, targets)
    book_page(doc, targets, "T3", "left")
    book_page(doc, targets, "T4", "right")
    t5_spread(doc, targets)
    t6_finger_zones(doc, targets)
    t7_color(doc, targets)
    pdf = os.path.join(OUT, "aura-test-pages.pdf")
    doc.set_metadata({"title": "Aura test pages " + VERSION, "creator": "scripts/make-test-pages.py"})
    doc.save(pdf, garbage=3, deflate=True)
    print(f"Wrote {pdf} ({doc.page_count} pages)")
    a3 = pymupdf.open()
    t8_a3_full_field(a3, targets)
    pdf3 = os.path.join(OUT, "aura-test-page-A3.pdf")
    a3.set_metadata({"title": "Aura test page A3 " + VERSION, "creator": "scripts/make-test-pages.py"})
    a3.save(pdf3, garbage=3, deflate=True)
    print(f"Wrote {pdf3} (A3 landscape)")
    with open(os.path.join(OUT, "targets.json"), "w") as f:
        json.dump(targets, f, indent=1, ensure_ascii=False)
    print(f"Wrote {OUT}/targets.json")


if __name__ == "__main__":
    main()
