# Aura Scanner

A native macOS app for the **CZUR Aura** overhead book scanner. It replaces CZUR's software: no account, no serial number,
no network. Put a book under the scanner, press the foot pedal, and get flat, straight, finger-free pages as a
searchable PDF.

> **Not official CZUR software.** This app is an independent project. It is not made, endorsed or supported by
> CZUR. "CZUR" and "Aura" are CZUR's trademarks, used here only to say which scanner the app works with. Use it at
> your own risk; for CZUR's own software and support, see CZUR's website.

![Scanning: the live picture of an open book, the scan options and the page strip](docs/screenshots/scanning.png)

![Processing: a flattened page with crop handles and the processing options](docs/screenshots/processing.png)

## What it does
- **Live picture** of the scanner camera, and a **Scan** button, the **foot pedal** or **Space** to capture.
- **Book mode**: uses the Aura's laser lines to **flatten curved pages**, **splits the spread** into two pages at the
  gutter, **straightens the text lines** and **removes fingers** at the page edges.
- **Booklets** that lie almost flat: Book mode squares up each page from its paper corners instead.
- **Two shots per page** (optional): scan twice with your fingers in different places; the second shot fills in what
  your fingers covered.
- **Flat mode** for single sheets.
- **Mark straight lines**: where a page has no text (tables, drawings), draw along an edge or rule that should come out
  straight.
- **Adjust pages**: turn, angle, brightness, contrast, crop (drag the handles on the page).
- **Export** the selected pages (or all) as **PDF**, **PDF with OCR** (searchable text, Apple's on-device text
  recognition) or **PNG** files.
- Every raw photo is kept, so you can change the processing of any scan later, also after quitting: **File › Open
  Earlier Run…**.

## Requirements
- A Mac with macOS 14 (Sonoma) or later.
- A CZUR Aura (USB 04fc:1101), with its foot pedal if you have one.
- To build it: Xcode or the Xcode Command Line Tools (Swift 6).

## Install
```bash
git clone https://github.com/chatchavan/czur-aura-scanner.git
cd czur-aura-scanner
make run
```
`make run` builds `build/Aura Scanner.app` and opens it. Copy the app to `/Applications` if you like.
Other targets: `make help`.

## First run
1. **Quit CZUR Scanner** if it is installed: its helper can hold the scanner. Aura Scanner warns you in the live
   picture while CZUR Scanner runs, with a **Quit CZUR Scanner** button.
2. Connect the Aura by USB and switch it on, then **short-press the knob** to put it in scanner mode (a long press or
   a second press can drop the USB connection).
3. Allow **camera access** when macOS asks. If you said no: System Settings › Privacy & Security › Camera.
4. The live picture appears. The status bar says *Ready* when you can scan. If it stays black, switch the Aura off and
   on and short-press the knob again; the app picks it up without restarting.

## Scanning a book
1. Choose **Scan mode: Book**. Open the book on the black mat, the spine under the middle line.
2. Press the **pedal** (or Space, or Scan). The Aura shows its laser lines for a moment; keep the book still.
3. The two pages appear in the strip at the bottom, which scrolls to show them. Turn the page and press the pedal again.

Tips:
- Hold the pages at the edges; fingers there are painted out. For fingers that cover text, turn on **Two shots per
  page** and move your fingers between the shots.
- A sound and an orange warning mean a scan went wrong (for example, laser lines not found): scan that page again.

## Fixing a page
Click a thumbnail to see the page and its options on the right:
- **Book / Single sheet / Original** changes how that scan is processed. *Original* is the photo as taken.
- **Page shape** (Book): *Automatic* flattens clearly curved books with the laser lines and only squares up the paper
  corners of booklets; the line below it says which one it used. *Flat* and *Curved* force one of them.
- **Split into two pages** cuts the spread at the fold. If the cut is in the wrong place, click **Adjust Fold…** and
  drag the line onto the fold; *Reset Fold to Automatic* goes back.
- **Hold ⌥** to see the original photo for a moment.
- **Mark Straight Lines…**: drag along an edge or rule that should be straight. Click a line to select it, click it
  again to add a bend and drag the points onto the curve, press Delete to remove it. Esc or *Done Marking* ends.
- **Adjust page**: turn, brightness, contrast and crop. Drag the crop handles on the page or use the sliders
  (their range is set in Settings).
- **Copy Adjustments** (⌘⇧C), select other thumbnails, then **Paste Adjustments** (⌘⇧V or right-click): copies the
  page edits and the processing options.

- **Duplicate** (⌘D or right-click a thumbnail): a second version of the page from the same photo, with its own page
  edits and processing options. For example, keep one version of a spread as *Book* and one as *Original*. Only scans
  made in Book mode have the laser lines needed to flatten curved pages; this is the same for their duplicates.

## Selecting and exporting
- Click a thumbnail to select it, **Shift-click** for a range, **⌘-click** to add or remove one; **All** / **None**.
- Right-click thumbnails to **move** them, **Exclude from Export** (an X; reversible) or **Remove** them (their images
  go to the Trash).
- **Reveal in Finder** (right-click or the View menu) shows the image files of the selected pages: the processed pages
  without your turn, crop, brightness and contrast edits. Use Export for the edited pages.
- **Export ▾** writes the selected pages, or all pages when none is selected: **PDF…**, **PDF with OCR…**, **PNG…**.
  Excluded pages are always left out. The dialog opens where you exported last.

## Settings
**Aura Scanner › Settings…** (⌘,):
- **Text recognition languages** for PDF with OCR (English, German and Thai by default; fewer languages are faster and
  more accurate).
- **Maximum crop on each side**: the range of the crop sliders (75 % by default, 5 to 90 %). A lower maximum makes small
  crops easier to set. The crop handles on the page are not limited.
- **Automatically move past captures to the Trash** after a number of days (off by default; checked at launch).

## Keyboard
| Key | Action |
| --- | --- |
| Space | Scan |
| ← / → | Previous / next page (after clicking a thumbnail) |
| ⌥ (hold) | Show the original photo of the selected page |
| ⌘⇧C / ⌘⇧V | Copy / paste adjustments |
| ⌘D | Duplicate the selected pages |
| Delete | Remove the selected marked line (while marking) |
| Esc | Stop marking lines or adjusting the fold |
| ⌘N / ⌘O | New run / open an earlier run |

## Where your files are
- Each session ("run") is a folder in `~/Library/Application Support/AuraScanner/captures/`: raw photos
  (`capture-NNN.png`), laser frames, processed pages and `captures.json` with your edits. *Show Captures in Finder*
  opens it.
- Log: `~/Library/Logs/AuraScanner/aura.log`.

## Privacy
The app makes no network connections. Text recognition runs on your Mac.

## Limitations
- Pages with large red or orange pictures are harder for the laser lines: if a spread comes out distorted, scan it
  again or set its processing to *Single sheet*.
- The foot pedal can't be detected until you press it.
- Pressing the scanner's knob can disconnect it from USB; switch it to scanner mode again.
- Only the CZUR Aura is supported.

## For developers
Swift package: `Sources/AuraApp` (SwiftUI app), `Sources/AuraCore` (processing, export), `Sources/AuraDevice` (USB/UVC
and the CZUR commands), `Sources/aura` (command-line tool, `make cli`). Tests: `make test`. Research, the decoded
device protocol and design records are in `docs-dev/`; `CLAUDE.md` has the working notes.

## License
MIT, see [LICENSE](LICENSE). The app icon uses two [Lucide](https://lucide.dev) icons (ISC, see
`scripts/icon/LUCIDE-LICENSE`).
