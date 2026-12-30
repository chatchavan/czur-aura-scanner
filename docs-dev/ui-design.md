# Main window layout (2026-12-05)

Designed on a Claude Design canvas: "Aura Scanner layout", https://claude.ai/artifact/FXiaii1rYiL9rFtgws9WAB
(page "New design"; page "Current version" breaks down the layout before this change, for comparison).

## Layout
- Big view (live picture or the selected page) with the inspector on its right (300 pt).
- Bottom row: Live tile (always visible; crossed-out camera when the scanner is off), the page strip, and All / None /
  Export ▾ at its right end. Status bar below.
- Inspector, live picture selected: Scan options (Scan mode Book/Flat, Two shots per page, Scan + pedal note, scan
  warning, Open Earlier Run… / Show Captures in Finder at the bottom). After shot 1 of 2: orange box, Scan Shot 2,
  Discard Shot 1.
- Inspector, page selected: Processing › Scan N (Book / Single sheet / Original, page shape, split + Adjust Fold…, fingers, 2nd shot),
  Straighten (text lines, Use marked lines, Mark Straight Lines…, Level the page, Angle), Adjust page (turn, reset,
  brightness, contrast, crop insets, Remove Page…), processing notes, Copy Adjustments.

## Decisions
- Thumbnails: click selects one, Shift-click a range, ⌘-click adds/removes. The inspector edits the last clicked page.
- Export ▾: PDF…, PDF with OCR…, PNG…; writes the selected pages, or all when none is selected; excluded pages never.
- Exclude from Export (X over the thumbnail) keeps the page; Include in Export brings it back. Saved in captures.json.
- Remove… asks first, then moves the page image to the Trash (and the capture's photos once no page of it is left).
  No undo, no keyboard shortcut. Reprocessing leaves removed parts out (`Capture.removedParts`).
- Copy / Paste Adjustments (⌘⇧C / ⌘⇧V, thumbnail menu): page edits plus the scan's processing options; marked lines
  stay with their own photo. Changed scans are processed again.
- Duplicate (⌘D, thumbnail menu; 2026-12-30): the pages get a scan of their own ("Scan 3 copy") right after the
  original, with copied photos (APFS clones, almost no space), so removing either never touches the other's files.
  Rejected: two captures sharing the photo files (Remove would need reference counts). A duplicate takes the next file
  number, so the numbers of later scans skip one. Duplicating one page of a spread gives only that page; as Single
  sheet, Original or unsplit it shows the whole photo, and split again only that page returns (`removedParts` applies
  only when processing gives several pages; before, such a page vanished).
- Reveal in Finder (View menu, thumbnail menu; 2026-12-30): selects the processed page images (`page-NNN-k-vV.png`),
  not the original photos; page edits are not in these files.
- Hold ⌥: show the original photo while held (replaces the Show original photo toggle).
- Crop: handles on the page (corners/edges move a side, inside moves the frame); the inset sliders stay.
  Settings › Maximum crop on each side (one value, 5-90 %, default 75; 2026-12-30) is the range of the sliders only: a
  low value gives fine control, and the handles still crop freely. A slider extends to the current inset if that is
  larger, fixed during a drag. At least 10 % of the page always stays (it was 45 % per side everywhere before).
- Marked lines: hover previews the start point, drag draws a 2-point line; click selects (thicker), click the selected
  line to add a bend point, drag points; Delete removes; Done Marking or Esc ends. `useCues` turns them off without
  deleting them.
- Page shape (Book; 2026-12-30) replaces the checkbox "Flatten curved pages": Automatic / Flat / Curved, with a line
  below saying what Automatic used and why. Older runs: on opens as Automatic, off as Flat; their pages change only when
  processed again. Rejected: one checkbox that decides by itself (can't force the laser when it decides wrong); "Split at
  fold" under Single sheet (the user must know beforehand that Book fails, and there are two ways to the same result).
  Text-line and marked-line straightening work on curved pages only; marked lines make Automatic choose Curved.
- Adjust Fold… (2026-12-30): the fold as a line on the original photo; drag an end or the whole line, the pages are cut
  again on mouse up. Stored per scan (`CaptureOptions.fold`), not pasted to other scans. Done or Esc ends.
- The page strip scrolls to the current page whenever that changes (2026-12-30), only as far as needed. A new scan selects
  its last page, so its thumbnails come into view and you can go on scanning with the pedal alone. One rule for scans,
  duplicates, removals and reopened runs, rather than a special case for scanning from the last page.
- ← / → select the previous / next page while the page strip has the keyboard focus (a click on a thumbnail gives it;
  2026-12-30). Not window-wide shortcuts: sliders and text fields use the arrows too.
- Space scans from anywhere in the window and switches to the live picture.
- Settings (Aura Scanner › Settings…): move runs older than N days to the Trash at launch (off by default); text
  recognition languages for PDF with OCR (English, French, German, Spanish, Thai, Italian, Japanese, Chinese
  Simplified; default English, German, Thai; at least one). Vision accepts all eight together (checked 2026-12-05).
- Export dialogs open in the folder of the last export (Documents at first).
- CZUR software running (CZUR Scanner.app, bundle id `com.czur.*`, or its root helper, checked by process path every
  2 s): orange warning in the live area (over the picture if there is one) with Quit CZUR Scanner; status bar too.
- Dropped from the old sidebar: mode hint text, camera name/format and pedal count, global Remove fingers toggle
  (new scans remove fingers; change it per scan).
