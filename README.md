# Aura Scanner

A native macOS app for the CZUR Aura overhead book scanner, without CZUR's software and without network access.

Status: early skeleton. Live preview, capture from the scanner's camera, a page strip, page adjustments (turn, straighten,
crop, brightness, contrast, remove) and export to a searchable PDF (Apple Vision OCR) or PNG files. Book flattening,
finger removal, page splitting and the foot pedal come after the scanner's protocol is verified on the device.

Build: double-click `Ω build Aura Scanner.command` (needs Xcode). The first launch asks for camera access.
Before use, switch the Aura to scanner mode (short press on the knob) and quit CZUR Scanner if it is installed.

Probe tool: `swift build && .build/debug/aura --help`. Research and design notes: `docs-dev/`.
