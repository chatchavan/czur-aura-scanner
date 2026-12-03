# Aura test pages

`aura-test-pages.pdf` (7 pages) and `targets.json` (position of every printed feature in mm from the sheet's top-left
corner) come from `scripts/make-test-pages.py`. Regenerate with:

    uv run --with pymupdf --with segno python -I scripts/make-test-pages.py

## Printing
- Print at **100 % / actual size** (no "fit to page"), on plain white matte paper. Check the 100 mm line at the bottom of
  each page with a ruler and note the real length: the printer may scale by a few tenths of a percent.
- T7 needs a **color** printer for its color and skin-tone patches; on a black-and-white printer it still serves as a
  gray and exposure page.
- Print T3 and T4 on **separate sheets** (they become the left and right page of a book). Print T5 single-sided.

## What each page tests and how to scan it
Always: black mat under everything, Aura in scanner mode, no daylight from a window (manual). Keep each raw scan in
`Sample/scans/<page>-<setup>/` (lossless PNG or the original JPEG) with a line in a README about the setup.

| Page | Purpose | Scans to make |
|---|---|---|
| T1 Flat field | Scale (px/mm) in x and y, focus across the field (Siemens stars in the centre and corners), gray response, OCR accuracy at 6-12 pt | Flat in the centre of the mat; then moved to a corner; then turned 90 degrees |
| T2 Dot grid | Lens distortion and perspective (flat); flattening ground truth (curved) | Flat; bent in an arc (hold or tape the edges); laid on top of an open thick book so it curves into the gutter |
| T3 / T4 Book pages | Book flattening, text-line straightness, gutter handling | Put T3 as the left and T4 as the right page into a thick book (tape the corners or slip them under the cover), scan the spread with the laser on |
| T5 Spread | Page splitting: two A5 pages with page numbers 1 and 2 | Fold gently at the dashed line (do not crease flat), scan as a book spread |
| T6 Finger zones | Finger removal must remove the fingers but keep the text and rules beside them | Hold the page flat with two fingers in the outlined zones, with and without the finger cots |
| T7 Color / exposure | White balance under the lamp, gray ramp, skin tones (finger detection), clipping in black/white areas, text on tints | Flat, lamp at each knob setting (high, medium, low); once with the side lights if fitted |

Each page has a QR code `AURA-T<n>-v1` (top right) so analysis scripts can tell the pages apart and find their
orientation; Apple Vision (`VNDetectBarcodesRequest`) decodes all seven from a 150 dpi rendering.
