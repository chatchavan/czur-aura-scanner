# CZUR Aura scanner (native macOS app)

Self-contained macOS app for the CZUR Aura overhead book scanner (USB 04fc:1101, UVC camera + vendor extension unit).
No CZUR software or network needed. Status 2026-12-07: the 2026-12-05 window layout (`docs-dev/ui-design.md`) ran with the scanner:
Book and Flat scans, pedal, Space, two shots, CZUR warning, live-picture recovery work. Fixes from that session (colored print,
hands, finger fill) are checked on the recorded runs only (`docs-dev/flattening.md`, "Colored print"). Regression tests:
`Tests/AuraCoreTests/ColoredPrintTests.swift`.

## Read first
- `docs-dev/WP0-research.md`: device facts, the decoded CZUR command set, feasibility, first-session checklist, decisions.
- `docs-dev/flattening.md`: verified device facts (pedal 0x10, laser, scale, preview crop) and the flattening model.
- `docs-dev/czur-5.5.1-xu-calls.txt` + `scripts/czur-xu-decode.py`: XU calls read from CZUR Scanner 5.5.1's binary.
- Sister project `~/local_git/SnapScan` (ScanSnap): code is copied from there, not shared (user's decision).

## Rules
- Never send firmware-upgrade XU commands (selectors 0x13, 0x14, 0x15). Ask the user before the first command that makes
  the device act (take photo, laser); read-only GET_CUR probes are fine.
- CZUR Scanner.app may be run as a reference only with networking off; never sign in or enter a serial.
  Its root helper (`/Library/PrivilegedHelperTools/com.czur.device.helper`) may hold the device: quit CZUR Scanner first.
- Repo: github.com/chatchavan/czur-aura-scanner (private). README is for Aura owners; keep it in step with the UI.
- The app makes no network calls. Design docs go in `docs-dev/`. US English UI.

## Layout
- `Sources/CUSB`: C over IOKit IOUSBLib: list USB devices, endpoint-0 control requests (no exclusive open needed).
- `Sources/AuraDevice`: `UVCDescriptors` (configuration descriptor parser: units, extension units + GUIDs, formats, still
  method/sizes, status endpoint), `USBDevice` (+ UVC GET/SET helpers), `CZURCommands` (CZUR XU selectors and 5-byte frames;
  firmware selectors always refused, unknown writes need opt-in), `Camera` (AVFoundation formats, `CameraSession` preview +
  frame grab), `AuraModels` (still size -> model, nominal dpi).
- `Sources/AuraCore`: copied from SnapScan (Bitmap, PDFWriter, TextRecognizer, Orientation, Deskew, PaperWhitener,
  FileNamePattern, ScanLog -> `~/Library/Logs/AuraScanner/aura.log`) + `PageEditor` (non-destructive adjustments: turn,
  straighten, crop, brightness/contrast) and `PageExporter` (PDF with OCR layer, PNGs), `Fold` (`FoldFinder`: crease in the photo; booklets are cut there without laser flattening), `TextLines` (straightens flattened pages along printed text lines and user-marked cues; `AURA_DEBUG_TEXT=1` prints the lines).
- `Sources/AuraApp`: SwiftUI window app (`AppModel`, `Views`, `Snapshot`); layout and UI decisions in `docs-dev/ui-design.md`. Raw captures in
  `~/Library/Application Support/AuraScanner/captures/<run>/` with `captures.json` (captures, pages, edits): File >
  Open Run reopens a run. `--snapshot <dir> --sample <run folder>` renders a reopened run.
- `Sources/aura`: CLI.
- `Tests/AuraAppTests`: `AppModel` page logic on a temporary run (selection, exclude, remove, paste, old manifests,
  cue and crop editing, duplicates). Test seams in `AppModel`: `trash` (replaces moving files to the Trash) and `autoProcess = false`
  (option changes don't reprocess). `Tests/AuraDeviceTests/Fixtures/aura-configuration.bin`: the Aura's real descriptor.

## Commands
- `make help` lists the targets: `make app`, `make run`, `make test` (`swift test --no-parallel`, no
  hardware), `make cli`, `make screenshots [RUN=<run folder>]` (README images in `docs/screenshots/`), `make clean`.
  After a build look for `error` in the output.
- App: `make run` -> `build/Aura Scanner.app` (via `scripts/build-app.sh`). `Ω build Aura Scanner.command` (calls
  `make run`) is local only and git-ignored: the owner's exception to the global convention. The CLI is inside at `Contents/Helpers/aura`.
- App icon: `swift scripts/make-icon.swift scripts/AppIcon.icns [docs-dev/app-icon-512.png]` (Lucide SVGs in `scripts/icon/`, ISC).
- Layout check without camera permission: `"build/Aura Scanner.app/Contents/MacOS/AuraScanner" --snapshot <dir> [--sample <folder of images>]`.
- Test pages: `uv run --with pymupdf --with segno python -I scripts/make-test-pages.py` -> `Sample/targets/` (A4 PDF, A3 PDF with T8, `targets.json`
  with every feature in mm; README says what to scan).
- CLI (read-only unless stated): `aura devices`, `aura descriptors [--save f.bin | --file f.bin]`, `aura formats`,
  `aura probe` (writes `Sample/probe-<date>/`), `aura get --selector 0x0a [--unit --length --request cur|len|info|min|max|def]`,
  `aura watch` (polls XU selectors, prints changes), `aura grab --out x.png [--size WxH]`,
  `aura command take-photo --yes` (ACTIVE: ask the user first).
  `aura process --mode book|flat|raw [--shape automatic|flat|curved --fold "x,y x,y" --no-split --no-deskew --no-text-lines --cue "x,y x,y"] --still s.png [--second s2.png --laser l.jpg --clean c.jpg] --out dir` (pipeline on files),
  `aura fold still.png...` (fold line and score),
  `aura laser frame.jpg [--still s.png --overlay o.png --clean c.jpg]` (laser lines; overlay shows lines, segments,
  left-out red), `aura process ... --laser-gain --camera-height` (geometry fits), `sudo aura status --capture` (UVC status endpoint; detaches the camera).
- Raw scans: `Sample/scans/` (git-ignored, see its README).

## Verified facts (2026-12-03)
- Control requests from a normal user process work (GET_DESCRIPTOR, XU GET_INFO/GET_LEN/GET_CUR, processing-unit brightness):
  no root, no exclusive open, no CZUR helper.
- AVFoundation lists MJPEG sizes as `420v` formats (decoded); so the Aura's still size should show up in `aura formats`
  if its MJPEG descriptor offers it.
- Not verified: anything while the camera is streaming (Claude's shell has no camera permission; `aura grab` fails there):
  run the app or `aura grab` from Terminal.
- Verified on the Aura 2026-12-03: see `docs-dev/flattening.md` (pedal = XU 0x10 while streaming; knob press drops USB).
- Swift exclusivity trap: closures capturing an `inout` parameter that another call also mutates crash at runtime
  ("Simultaneous accesses"): the descriptor parser is a mutating struct instead.
