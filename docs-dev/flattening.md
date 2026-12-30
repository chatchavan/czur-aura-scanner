# Book flattening, page split, finger removal (2026-12-03)

Measured on the Aura with the printed test pages (`Sample/targets/`); raw data in `Sample/scans/` (not in git).

## Device facts (verified 2026-12-03)
- **Pedal**: XU unit 1 selector 0x10 (GET 4 bytes) reads `7a 10 01 a7` while the pedal is down, `7a 10 00 a7`
  otherwise. It only changed while the camera was streaming (idle polling saw nothing). The take-photo command
  (`7a 10 a9 00 a7` on 0x0a) raises the same flag for ~0.5 s. The UVC status interrupt endpoint stayed silent
  (read with `sudo aura status --capture`, which detaches UVCAssistant).
  Pedal presence can't be read (2026-12-07, `aura watch` on 0x0a, 0x0e, 0x1b, 0x10 while streaming): unplugging and
  replugging the pedal changed nothing; only presses show (0x10 = 01 for ~0.65 s). Plugged straight into the Mac it
  does not enumerate at all (plain switch read by the Aura's firmware; `~/local_git/czur-foot-button`, 2026-12-07).
- **Laser**: three horizontal red lines appear for well under a second when the pedal goes down. In the burst
  recorded right after the press, only the first preview frame (~0.3 s) showed them; then the stream paused ~0.8 s.
- Selector 0x0e is the **serial number** query (SET `7a ff 00 10 a7` + 0x0f padding, GET returns `7a 30 00 10 a7`
  + 16 ASCII chars), not a hardware-trigger setting.
- **Scale**: 8.92 px/mm on the mat in the 4320x3240 still (226 dpi), equal in x and y, the same at the centre and the
  corners (flat A4 outlines, scans 1, 5, 6, 9, 19).
- **Preview**: AVFoundation's session preset replaced the requested 1536x1152 preview by 1920x1080 when the session
  started; that 1080p frame is a centre crop of the still: still = 2.249 x preview + (8.5, 411). `CameraSession.start`
  now re-applies the format after `startRunning` (the 4:3 case is assumed to be the full frame: not yet verified).
- Pressing the knob takes the scanner off USB (mode switch). Turning it changes the lamp.

## Model (`Sources/AuraCore/LaserLines.swift`, `BookFlattener.swift`)
1. Red segments (relative redness, works on paper and on the black mat), connected components, one sub-pixel y per column.
2. Baselines: where each line lies on the flat mat. A device constant (`AuraGeometry.matBaselines`, 4:3 preview
   scaled to 1536x1152): y = 0.00402 x + 429.7, 0.00173 x + 600.6, -0.00104 x + 752.25, the same within 0.5 px in
   all nine scans that showed both mat ends. Found per scan before (the 16:9 preview still is), the straight mat
   parts at both image edges, paired by nearest y; that failed when the book covered the mat ends (run 124249Z: a
   page edge taken for the mat, 6 px high, and no right end, so the line was taken as level): heights came out too
   low toward the right page's outer edge, by up to 11 px of displacement, and right pages wobbled whichever test
   page lay there. Red pixels count from redness 45 (was 70: the laser is faint toward a page's outer edge, a
   quarter of each line went unseen there; now 2-18 %).
   Before: the straight mat parts at both image edges, paired by nearest y. Every other segment belongs to the
   line whose baseline is the nearest one at or below it (a raised page only moves a line up). Red in the still (which
   has no laser), resampled to the frame, is left out first (`printMask`: red print, skin).
3. Per line, the segments form one left-to-right chain: the chain covering the most columns, where each vertical jump
   costs one column per pixel (beyond a 1:2 slope over the gap). A real step (book edge, gutter) pays off; a detour
   onto a red outline in a picture does not (magazine scan: the middle line had jumped 70 px onto a pink book
   outline and stretched single letters). Consecutive segments may share up to 20 columns (counted once): at the
   bottom of the gutter the dive and the other page's rise meet in a V, and with 5 the dive was dropped and bridged. Median filter, outliers out; columns without samples are interpolated.
4. Height z = displacement / (px per mm) / `laserGain` (0.60), only where the line lies on the page.
   Where the laser is not seen between the outermost measured point and the page edge, the displacement continues
   the trend of the last 40 measured columns (never rising, never below the mat) up to the page edge
   (`extendToPageEdges`). The line used to be bridged straight to the mat beyond the edge, so the height fell to zero
   on the page: that slope stretched T4's text near its outer edge up to 4x (2026-12-03, run 104104Z) and also
   explained the earlier "slightly magnified band" there. z is then smoothed over ±20 preview columns (~6 mm), over
   the page only and each side of the gutter on its own (`smoothOnPage`); ±4 left the laser's pixel noise in, which
   the perspective turned into word-sized jumps of the lines below the lowest laser line.
5. Height field: linear in y between the three lines, constant outside (continuing the trend of the last two lines
   made T3/T4 worse), box blur.
6. Perspective removal with camera height `cameraHeight` (350 mm): q = c + (p - c)(1 - z/H).
7. Unrolling: u = arc length along each row of (q_x, z), measured from one gutter column for all rows (from the frame
   centre, the varying arc over the gutter wall sheared the far page edge; per-row gutter columns tore the page); v = q_y. Inverted row by row, then column by column,
   sampled from the full-resolution still.
8. Gutter: deepest valley of the height profile between the two page tops; pages cropped to their paper.
9. Text lines (`TextLines.swift`, on by default, app "Straighten text lines", CLI `--no-text-lines`): the laser
   sees the height only along three lines, so each unrolled page is checked against its printed text. Lines: ink
   darker than 0.65 x the local background (half size), letters joined along rows (gap w/60), components wider than
   1/7 of the page, of text height, with paper above and below (not a page edge); the line's ends leave out pieces
   more than half a line height away (T4's bullet dots); points at the 85th percentile of the ink rows (near the
   baseline). Each line becomes level at its mean row (a cubic; a local residual followed descenders word by word); the row offset lives on an 8 px grid
   where each column only uses the lines over it (5 % beyond their ends: side-by-side columns do not mix), empty
   columns take the nearest covered ones. The left margin (robust straight line through the line starts) is made
   vertical. The correction is composed with the unrolling map, so the still is resampled once. Skipped with fewer
   than 6 lines (T2 dot grid, pictures) or a shift over 5 % of the page.
   Measured 2026-12-03 on five T3/T4 scans (per page): median bow 1.3-4.6 px -> 0.6-1.2 px, tilt spread
   0.9-2.0° -> 0.15-0.75° (one page 1.0°), margin lean up to 1.5° -> 0.0°; the T4 page that came out turned 1.3°
   is level. Magazine: straighter, no tearing (an earlier whole-width version tore where columns met). ~1 s per scan.
   Left: a band near T4's outer edge is slightly magnified (letters a few % larger), and line lengths vary ±1.5 %
   between rows: scale errors from the height field that level lines cannot show. Justified text (both margins)
   or the T2 grid could measure them.

**Warning** (since the red print is left out): the longest stretch of a line on the page where the laser was not seen
(interpolated), as a share of the line; from 30 % the app warns "move the book up or down a little and scan again".
Measured: T3/T4 9-12 % (gaps between words), magazine with a picture 24 % (flattened fine). Fewer than 3 lines also
warns. The red-print count below is now only reported by `aura laser --clean`.

**Red printing count** (`LaserLines.redPrintingNearLines`, earlier warning): red print can be taken for the laser. The frame
without the laser (last frame of the burst, skipped if it still shows the laser) is searched for laser-like red
(green/red < 0.55; skin is about 0.6-0.75) within 4 % of the frame height of each line. Red and skin pixels are
grouped into blobs; a blob over 1 % of the frame with less than 20 % deep red is a hand and does not count. Measured
(px per 1920x1080 frame): B/W test pages 0-5, hands (T6) 23-28, magazine with red text 161-325, T7 colour patches
~750. From `ScanProcessor.redPrintingLimit` (60) the app shows an orange warning and plays a sound: "move the book
up or down a little and scan again"; the pages are still kept. Fewer than 3 lines found also warns.

Superseded 2026-12-04 by the T2 fit (0.60 / 350, see "Scale on T2 in a book"). Earlier: `laserGain` and `cameraHeight` were fitted on T3/T4 in a book (grid search: text-line sharpness, crosshair spacing
176 mm). Refit 2026-12-03 on the app's 4:3 scan and the older 16:9 one: the text-line fan (tilt range over 8 bands
of rows per page) is lowest along gain 0.75 / height 260 (sum over both pages 1.65 and 1.45, against 2.15 and 1.9 at
300 mm). About 0.8° of fan per page remains that these two constants do not explain. On the flattened T3 page the top crosshairs measure about 176.7 mm (printed 176.0). Text lines on T3/T4
and the T2 dot grid come out straight; red printing (a magazine illustration) can confuse the line detection.

## Flat sheets and fingers (`PageProcessing.swift`)
- Sheet: Otsu mask at 1/4 size with skin and cot colours removed (hands are bright too), largest component, extreme
  corners, `CIPerspectiveCorrection`. A4 comes out 1873 x 2660 px (expected 1873 x 2649).
- Fingers: skin or yellow-cot colours, components that touch the outer 3 % of the page (cots: 10 %), not rectangular
  (printed colour patches are kept: T7), filled from the page edge with the row's paper colour. T6 bare fingers and
  cots are removed; a finger over text loses that text (no inpainting of content).
- Two shots (`FingerMerge.swift`, app toggle "Two shots per page", `aura process --second`): the page is scanned
  again with the fingers elsewhere. The second still is aligned to the first with Vision's homographic registration
  (hands blacked out; the matrix convention is picked by the smallest difference), and the first shot's finger mask
  (skin/cot colours, row and column spans filled so the cot's black-and-white pattern counts too, dilated w/150) is
  filled from the second shot where that one has no finger, with a feathered edge and a brightness gain. Spots
  covered in both shots go to the single-shot fill. Book mode uses the first shot's laser frame. On T6 (scans 17 + 18,
  bare fingers vs cots) the text under the lower fingers comes back unchanged; no ghosting (~2 s per page).

## Scanner test session 2026-12-03 (app, 4:3 preview)
Book: T2 + magazine twice (moved), T3/T4 twice: all flattened and split correctly, no warnings. Flat: T1 alone and
held by hand (fingers removed), T6 two shots: clean. PDF export with OCR: text layer on every page. Fixed after it:
- Two shots in book mode tore a page: the line search was masked with the merged photo, where the hands were already
  replaced, so the laser on the fingers counted as page (71 mm). The first photo (hands included) is the reference now.
- A flat sheet in book mode was split in two: no gutter and under 8 mm high now means one sheet (flat-mode crop).
- The crop sliders looked like zoom (the cropped preview was scaled to fill the pane): the preview now shows the whole
  page with the cut-off part dimmed.
- A T1 held up by hand came out 231 x 327 mm (A4 is 210 x 297): a sheet lifted off the mat is closer to the camera;
  flat mode does not correct the scale for that.

## Marked straight lines (cues, 2026-12-03)
For pages without text (grids, tables, pictures): in the Scan N panel, "Mark Straight Lines…" shows the original
photo; clicks along a rule, edge or row of dots make a polyline, Finish Line (Return) adds it, Undo (Cmd-Z) removes
the last point or line. Cues are stored per capture as fractions of the first photo (`CaptureOptions.cues`), so they
survive reprocessing; CLI `aura process --cue "x,y x,y ..."` (still pixels, repeatable).
In the flattener only the clicked points count (turned with the book when it is turned upright, then located on each
unrolled page by searching the inverse map: nearest node, one Newton step): two clicks say "these points are level",
more clicks give the shape. An earlier version also used the straight segments between clicks, but on a curved page
the feature curves away from them, and straightening them sheared the text near the cue (T4 header and ruler). Mostly horizontal cues join the
text lines (a cue replaces a text line on the same row); mostly vertical cues and the text margin form the column
field (`du` on the same 8 px grid as `dv`). Text lines still need 6; cues work alone.
Measured on T2 in a book (three rows of dots marked, every 4th dot clicked): the marked rows' bend 8.4 -> 2.9 px and
5.1 -> 2.0 px, tilt within 0.1° (about the precision of a click). Rows between the cues improve less (tilt spread
1.05 -> 0.85°): mark more lines where it matters.

## Post-hoc processing (app, 2026-12-03)
Each scan is a capture that keeps its raw files (`capture-NNN.png`, `capture-NNN-b.png` for a second shot,
`laser-NNN.jpg`, `clean-NNN.jpg`) and its own options, listed in `captures.json` in the run folder. Selecting a page
shows a "Scan N" panel: process as Book / Single sheet / Photo as taken (`ScanProcessor.Mode.raw`), flatten, split,
remove fingers, straighten, fill fingers from the second shot, and "Show original photo". Any change processes the
raw files again in the background and replaces that scan's pages (`page-NNN-k-vV.png`, V = processing version; page
edits are kept when the page count stays the same). CLI: `aura process --mode raw`, `--no-flatten`, `--no-split`,
`--no-deskew`.
Runs reopen (File > New Run / Open Run… / Open Recent Run, sidebar "Open Earlier Run…"): `captures.json` holds the
captures and the page list (file, capture, edits, dpi; saved 0.5 s after an edit). File paths are taken relative to
the folder, so a moved run still opens. Older manifests (only the capture array) open with each capture's newest page
files; a capture whose listed page files are gone is processed again; a capture with no listed pages was removed by
the user and stays removed. The run folder is made on the first scan (no empty folder per launch).

## Scale on T2 in a book (2026-12-03/04, run 093106Z scans 1+2)
Dot grid (5 mm, complete rows of 35 and columns of 48 dots). With gain 0.75 / height 260: spacing along a row within
±2 % over the page, but the last 3-4 dot columns before the gutter 3-14 % too close (spacing profile 7.4 % and
11.1 % peak to peak). In 3-D, using the flattener's height field, each 5 mm step came out 4.3-4.6 mm there: the
height fell only ~73 % as steeply as the dots need. Two causes:
- Scale of the height: 0.75 / 260 was fitted on text-line straightness, which hardly depends on the absolute height.
  Fitting gain and camera height so that every dot step is 5 mm in 3-D (with a free overall scale for the printer):
  0.60 / 350 (rms 0.110 -> 0.090 mm). Text pages score the same (tilt and bow over 12 T3/T4 pages); 350 mm matches
  a ~70° lens for the 484 mm field, 260 mm would need ~86°.
- Scan 2 (book turned 1.6° upright): the dive into the gutter was a segment of its own that overlapped the other
  page's segment by 7 columns; the chain allowed 5, dropped the dive and bridged 85 columns straight.
After both: spacing profile 3.0 % and 4.0 %, the gutter columns -1/-2 %; text-line tilt spread over 12 T3/T4 pages
12.3° -> 9.4° (summed). Tried and not kept:
- Per-line gain `laserGain + slope x (centre - line) / cameraHeight` (perspective term): slope 0 is best at every
  setting from -2 to +2.
- Local straight-line fit instead of the ±20-column average for the height: no effect.
- Outlier test on the laser line against a 15-column median as well as the 61-column one: kept more of the V, but
  also kept noise of the faint laser on the outer page, which enlarged the words next to the gutter and waved the
  outer edge on the 2026-12-03 right pages.

## Colored print (magazine, 2026-12-07, runs 113610Z and 114713Z)
A spread with a large orange and blue illustration on the left page:
- **Out of memory.** The line search took the orange print for the laser (one line 334 px off), the heights came out
  absurd and unrolling asked for hundreds of GB (the app was force-quit). Now `flatten` gives up above 120 mm lift or
  an unrolled size over 3x the frame: the spread is split unflattened with a warning.
- **Laser minus laser-off frame** (`LaserLines.laserAdded`). The laser frame is shot with other camera settings than
  the clean frame (darker, more saturated: orange 166,76,26 -> 166,36,2), so a plain difference keeps the print. The
  expected redness is learnt per clean colour (median laser-frame redness per 16^3 colour bin); only pixels 40 above
  it remain. Used for the line search and the spine tilt only when `redPrintingNearLines` > 2000 (magazines 22 000+,
  text pages up to 514): always on, it changed the turn of two 12-03 scans (one to -59°). With it all three lines
  follow the laser across the orange; the 15 earlier scans give the same results as before.
- **Paper crop** used luma: the saturated blue page counted as mat and was cut off, and the split fell inside the
  right page. Now the brightest channel; only the magazine pages changed.
- **Finger removal** smeared the orange areas (14-16 % of the page, mean saturation 0.6-0.8). Components over 6 % of
  the page or above 0.7 mean saturation are now left alone (fingertips 0.3 %, 0.38; T6 bare fingers and cots still
  removed).
- **Finger fill** used one paper colour per row (the bright end of the whole row): white over a blue margin. Now per
  column, blended from the bright end of 15 unmasked pixels above and below the finger. Fingers covered in both shots
  of a two-shot scan fall back to this fill. The mask grows by w/150 (was w/300: a thin rim of fingertip edge stayed
  on T6). Averaging the fill over neighbouring columns was tried and left grey bands: per column it stays.
- **Hands with subtraction** (run 130244Z scan 2, two shots): the hands moved between the laser-off and the laser
  frame, so subtraction kept them and the lines latched onto skin. Skin (below 0.6 saturation, from the photo taken
  with the laser frame) is now greyed out of the laser-only image. The spine tilt then read 59.5°: tilts over 20° are
  ignored. The scan flattens (19 mm), the fingers are filled; the 12-03 scans are unchanged.

## Flat booklets (2026-12-30, run 134319Z, stapled A5 booklet, 10-12 mm high)
Book mode was usable on 3 of 8 spreads; Single sheet plus a hand crop was fine on all. Causes:
- Gutter: the left page lay as a ramp up to the fold, a step and not a valley, so the fallback (darkest column) cut
  through a blue flowchart (scan 15); the dip between a finger and the page passed for the gutter (scan 20).
- Heights: a finger counted as page (25 mm); skin tones and red in artwork passed for the laser (22-25 mm on one line).
  The red print count was about 1200, below the 2000 for subtraction. Lowering the limit to 300 fixed scan 23 but turned
  scan 25 by a false 7.8°: rejected.
- `paperBounds` cut a page off above a wide dark photo. Now everything between the first and last bright pixel of a
  column counts as paper.
What changed:
- **Automatic** (`ScanProcessor.PageShape`): the height is the median of the three lines' maxima, so one stray line does
  not count. Under 15 mm (`curvedMM`): flat. Measured: booklet 9-13 mm, books and magazines 19-50 mm. Lines that disagree
  by more than max(6 mm, 40 %) on a high book: flat, with a warning.
- **Flat**: each page is squared up on its own from two paper corners and the two ends of the fold
  (`PageProcessing.splitAtFold`), sized by its mean edge lengths (CoreImage's own guess was up to 5 % too tall).
- **Fold in the photo** (`FoldFinder`): the line within 8 % of the paper width from the middle that shows a crease (thin
  dark line or brightness step) in the most rows; each row counts at most once, so text and pictures don't win. Score:
  flat spreads 0.86-1.00, single sheets and covers 0.34-0.66, limit 0.78. Without a fold the scan stays one page. On
  curved books the raised pages can move the fold out of the window: there the laser valley decides, and the photo's
  fold only steps in without a valley or when the two are over 10 % of the paper width apart.
- Hands (skin colour) are left out of the page area for the heights.
Checked on 41 captures: 19 flat spreads cut at the fold (by eye), single sheets stay one page, the 11 curved scans come out
identical or within 2 px.
`aura fold <stills>` prints the fold and score; `aura process --shape automatic|flat|curved --fold "x,y x,y"`.

## Open
- Run 124249Z scan 3: the laser turned the book 1.9° one way while the fold in the photo leans 1.8° the other way
  (seen 2026-12-30, unchanged since before). The photo's fold may be the better source for the turn.
- Paper corners (`PaperOutline`) use luma: a dark or saturated page (magazine 114713Z scan 2) gets wrong corners in Flat and
  Single sheet.
- Local scale errors near the outer edge (see step 9); refit gain/height with T2 on a second book (right page too).
- Verify the 4:3 preview mapping and the laser frame pick in the app (first scan with the new build).
- The CZUR still protocol (0x17 still size, 0x0b/0x0d) is still unused: stills come from the largest AVFoundation format.
- Laser data selector 0x18 (`aura watch` showed it changing during streaming): unknown; the camera-based method works.
- Refit `laserGain`/`cameraHeight` with more book scans (T2 on a book with a still); per-line gain (B term) if needed.
