# WP0: research before the scanner is connected (2026-12-03)

Goal: a self-contained native macOS app for the CZUR Aura (book and flat scanning, flattening, finger removal, foot pedal,
page split, PNG/PDF, OCR, live preview, adjust: remove page, crop, straighten, brightness/contrast).
Nothing here has been tested on the device yet. Labels: **[verified]** = seen locally or in a primary source,
**[decoded]** = read from CZUR's binary, not yet tried on the device, **[guess]**.

## 1. The device

Manual (`References/CZUR Aura Book Scanner.pdf`):
- Inside: 32-bit MIPS CPU, 14-20 MP sensor, LCD on top (preview area, "USB connected", "X/Y transferred"),
  **three laser lines** used for book flattening, LED lamp (knob: long press on/off, short press lamp/scanner mode).
- Ports: USB-B to the computer, **USB-A for the foot pedal (on the scanner, not the Mac)**, 9 V DC, side-light connector.
- Black mat is "essential" for CZUR's algorithms (page/finger detection against black). Finger cots for finger removal.
- During capture the laser is on; the page must not move until the laser goes off (~2 s per scan).
- Video MJPG, stills JPG. Highest resolution 4320x3240 to 5248x3936 depending on model.

USB identity **[verified]** (Debian user log of an Aura Pro, and CZUR's own `DeviceList.plist`):
`04fc:1101`, "Sunplus / iCatchtek", **plain UVC 1.00**, Linux creates an `input: CZUR` device = UVC status interrupt
endpoint (camera button / still trigger: likely how the pedal arrives). **All Aura variants share 04fc:1101**; CZUR tells
them apart by a device-type query (see 3), not by PID. ET/Shine models are `1e4f:xxxx` (not our concern).

Per-model table from CZUR's `device_config_compact.json` **[verified]** (all: preview 1536x1152, `Laser: true`,
`ImageTransferProtocol: true`, `ExposureSettings: true`):

| Still size | ~dpi (CZUR "ActualDPI") | Models (hardware ids) |
|---|---|---|
| 4320x3240 (14 MP) | 234 | Aura (ET14N), Aura Pro (ET14R/ETR14), Aura Home, Aura X Pro |
| 4608x3456 (16 MP) | 250 | Aura (ET14G), Aura Plus (ET14P), Aura Max, Aura Edu, Aura X Edu |
| 4896x3672 (18 MP) | 265 | Aura (ET14J/ET14T/ETJ14), Aura S, Aura Plus, Aura Max |
| 5248x3936 (20 MP) | 284 | Aura Plus/Max/Pro/S Pro (ET14K/L/Q/Y, ETK14...) |
| 5696x4272 | 308 | Aura X Plus |

"dpi" is CZUR's figure for an A3-ish field of view; we will measure our own with the calibration sheet.

## 2. Existing code (security/privacy audit done)

| Source | What it is | Verdict |
|---|---|---|
| `CZUR-Developer/czur-sdk-open` (Apache-2.0) | Local HTTP/WebSocket server wrapping **closed** CZUR libraries (not in the repo); licence server + API keys + per-call quotas. Useful only as a feature checklist (page modes, colour modes, `laser_path`, `HardGrab` = hardware trigger event, size table). | Safe to read, nothing to link. |
| `thomasbutzbach/czur-scanner-wrapper` (MIT, Linux, 1 commit) | Starts CZUR's Linux app and watches its output folder. Direct capture attempts failed. Confirms CZUR writes `_src`, `_laser`, `_thumb` files. | Safe, nothing to borrow. |
| `sandraschi/ocr-mcp` (MIT) | Generic OCR MCP server; CZUR "support" is docs-only ("coming soon"). Cloud OCR options, `trust_remote_code=True`. | Do not reuse. |
| `/Applications/CZUR Scanner.app` 5.5.1 (installed here) | Reference implementation, inspected statically only (never run by me). See 3. | Read-only reference. |

Privacy notes on CZUR Scanner 5.5.1 (strings): Aliyun OSS Beijing upload (`uploadFailureFiles.do`), `ai.czur.com` cloud
features, `internal.czur.cc/.../v_f_u.do?sn=` (firmware check with the serial), serial-number activation, ABBYY
FineReader engine for OCR. Our app makes **no network calls**.

**Side effect to know about:** CZUR Scanner installed a root helper at `/Library/PrivilegedHelperTools/com.czur.device.helper`
(`/Library/LaunchDaemons/com.czur.device.helper.plist`, on demand, not at load) on 2026-12-03 05:29. It uses libusb + libuvc
and can detach the macOS camera driver. If it holds the device while our app runs, we must quit CZUR Scanner first
(same story as ScanSnap Home in SnapScan).

## 3. How CZUR Scanner drives the Aura [decoded]

Architecture (class and method names in the binary):
- `CZUVCManager`: **AVFoundation** `AVCaptureSession` for the live preview (`setupAVCaptureSession:format:`,
  `getAVCaptureDeviceFormat:width:height:`), plus `_sendControlRequest:` = USB control requests through IOKit from the
  normal app. So **no root/helper should be needed for the Aura** (the helper log line "Device does not need Helper, skip"
  and `needsHelper=` in `CZDetectedDevice` suggest the helper is for other models). [guess until tested]
- `CZCommand`: all device commands are **UVC extension-unit GET_CUR (0x81) / SET_CUR on unit "1"** (the `at:` argument;
  confirm against the XU descriptor) with these selectors. Full list: `docs-dev/czur-5.5.1-xu-calls.txt`
  (from `scripts/czur-xu-decode.py`). Commands are 5-byte frames **`7a <group> <cmd> <arg> a7`**.

| Selector | Len | Use (method) | Payload seen |
|---|---|---|---|
| 0x0a | GET 4 | status word (first method of CZCommand) | |
| 0x0a | SET 5 | **`czur_takePhoto`** (device types 0,1,4,5) | `7a 10 a9 00 a7` |
| 0x0d | SET 5 | `czur_sendFileValidateOrderSuccess:` (ack after a still arrived) | `7a 30 a9 20 a7` ok / `7a 30 a9 00 a7` |
| 0x0b | GET 256 | read after the ack | |
| 0x0f | SET 5/6, GET 256 | device type ("Device Type: %@"), exposure switch, `7a 30 b9 e8 03 a7` (0x03e8 = 1000) | |
| 0x16, 0x17 | SET 5/256, GET 256 | UID ("UID = %@"), still resolution (`czur_setStillResolutionWidth:height:iterpolation:` SET/GET 8) | |
| 0x18 | SET/GET 4096 | **laser data** in 4 KB chunks (`czur_getLaserData:`, "laser config length", "laser received %d/%d") | |
| 0x19, 0x1e, 0x1b | | laser transfer control | `7a 30 c3 00`, `7a 10 ab a7` |
| 0x0e | SET/GET 21 | `czur_setHardTakePhotoStatus:` (enable the **hardware trigger = pedal**?) | read-modify-write |
| 0x12 | SET/GET 5 | image-quality profile (`czur_switch_iq:` / `czur_get_iq`) | |
| 0x1d | SET/GET 30/64 | device id / `czur_hard_stop_uvc` | |
| 0x13, 0x14, 0x15 | | firmware upgrade (**never send**) | |

Other facts: the still arrives as a **big + small JPEG pair** (`stillImageBigPic:size:smallPic:size:`) plus a separate
**laser image/data** (`receivedPairFiles:laserPath:`); `openDeviceWithOpenGLView:hardTake:` = open with hardware trigger.
How the big still travels (UVC still-image method 2/3 over the video endpoint, or bulk XU reads) is **unknown**: first
thing to find out on the device.

## 4. Feasibility and risks

| Feature | Plan | Risk |
|---|---|---|
| Live preview | AVFoundation, 1536x1152 MJPEG | Low |
| Full-res still | (a) AVFoundation at the largest MJPEG format if offered; (b) the CZUR still protocol (XU 0x0a take photo + still pipe) | **Medium-high**: decides architecture |
| Foot pedal | UVC status interrupt endpoint (button event) and/or XU 0x0e; read via IOUSBHost/IOKit | Medium |
| Laser lines | XU 0x18 laser data, or a frame with lasers on | High (undocumented); not needed for v1 |
| Book flattening | v1: our own model from page outline (top/bottom page edges on the black mat) + text lines (page-dewarp cubic sheet, MIT, port to Swift/Accelerate). Later: laser curves | Medium |
| Page split | gutter = darkest/most curved vertical band between two page outlines | Low-medium |
| Finger removal | skin-colour (cots are a known colour) in the margin band, connected to the page edge, fill with paper colour | Medium |
| Flat paper | Vision `VNDetectDocumentSegmentationRequest` / rectangle on black mat, perspective correct | Low |
| OCR | Apple Vision (30 languages incl. de/th/zh; macOS 26 `RecognizeDocumentsRequest`) | Low (reuse SnapScan) |
| PDF/PNG | SnapScan `PDFWriter` (invisible text layer, verified position fix) | Low |
| Adjust UI | remove page, crop, straighten, brightness/contrast; non-destructive edits on kept raw stills | Low |

## 5. Reusable from SnapScan (`~/local_git/SnapScan`)
- `ScanCore`: `Bitmap`, `PDFWriter` (text layer), `TextRecognizer` + `Orientation`, `PaperWhitener` (local white balance),
  `Deskew` (projection profile, the 1.5 degree lesson), `FileNamePattern`, `RawStore`/`ScanAdjuster`/`PreviewRenderer`
  pattern (keep raw images, re-render with new settings), `ScanLog` (troubleshooting log without content).
- `scripts/make-calibration-page.py` + `analyze-calibration.py`: printed A4 target with frame, rulers, gray ramp, text.
  For the Aura: add an A3 variant and a curved-page test (print, bind or bend over a book).
- Build: `scripts/build-app.sh` (SwiftPM -> .app, ad-hoc signing), `--snapshot` test flags, `Ω` command.
- Not reusable: SANE/iX500 backends (the Aura is a camera, not a SANE device).

## 6. First session with the scanner (checklist, ~30 min; commands exist since 2026-12-03)
Quick version: quit CZUR Scanner, then `.build/debug/aura devices`, `aura probe` (read-only, writes `Sample/probe-<date>/`),
`aura watch` while pressing the pedal and turning the knob, then (with the user's OK) `aura command take-photo --yes`
while `aura watch` runs in a second Terminal, and `aura grab --size <still size>` from Terminal (camera permission).
1. Quit CZUR Scanner. `system_profiler SPUSBDataType`, `ioreg -p IOUSB -l -w0 | grep -A40 CZUR`: interfaces, endpoints.
2. Dump the full configuration descriptor (our probe tool): VideoControl units, **XU GUIDs and unit ids**, still-image
   frame descriptors (method 2/3?), status interrupt endpoint.
3. `ffmpeg -f avfoundation -list_devices true -i ""` and our probe's list of `AVCaptureDevice.formats`: is the full
   still size offered as a video format?
4. Read-only XU GET_CUR on selectors 0x0a, 0x0f, 0x1d (status, type, id): confirm unit id and frame format.
5. Press the pedal and the knob while logging the status endpoint and polling XU 0x0a.
6. With the user's OK: send take-photo (`7a 10 a9 00 a7`) and watch what arrives (video stream frame size jump,
   status endpoint, XU 0x0b/0x18 readable).
7. If 6 stalls: run CZUR Scanner once while capturing USB (`/var/log/com.czur.device.helper`, and if possible a
   USB packet capture) to see the order of commands around a scan.
8. Scan the test pages (`Sample/targets/aura-test-pages.pdf`, see `Sample/targets/README.md` for what to scan) and a
   real book spread on the mat; keep the raw files in `Sample/scans/`.

## 7. Decisions (user, 2026-12-03)
- **Window app** (live preview, page strip, adjust panel, export) plus a CLI for testing.
- **Copy** the needed SnapScan code into this repo (no shared package); the apps evolve independently.
- **Laser first** for book flattening: decoding the laser data (XU 0x18/0x19/0x1b/0x1e, `_laser` files) is a day-one
  priority on the device; the geometric/text-line model stays as fallback.
- CZUR Scanner may be run as a reference **offline only** (network off; never sign in or enter a serial).
