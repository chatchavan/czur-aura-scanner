# Aura Scanner: build, run, test. `make help` lists the targets.
# The app build itself is scripts/build-app.sh (SwiftPM release build, bundle, ad-hoc signature).

APP := build/Aura Scanner.app
APP_BIN := $(APP)/Contents/MacOS/AuraScanner
# A run folder (captures.json) to render the README screenshots from; it is copied first, never changed.
RUN ?= $(HOME)/Library/Application Support/AuraScanner/captures/2026-12-03T124249Z
SHOTS := docs/screenshots
TMP := $(shell mktemp -d -t aura-screens)

.PHONY: help app run test cli screenshots test-pages icon clean

help:  ## list the targets
	@grep -E "^[a-z-]+:.*## " $(MAKEFILE_LIST) | sed -E "s/:.*## /\t/" | expand -t 14

app:  ## build "build/Aura Scanner.app"
	scripts/build-app.sh

run:  ## build and open the app (CAMERA=C922 uses another webcam)
	scripts/build-app.sh run $(if $(CAMERA),--camera "$(CAMERA)")

test:  ## run the unit tests (no hardware needed)
	swift test --no-parallel

cli:  ## build the aura command-line tool (.build/debug/aura)
	swift build --product aura

screenshots: app  ## render the README screenshots from RUN into docs/screenshots
	@test -f "$(RUN)/captures.json" || { echo "No run at RUN=$(RUN)"; exit 1; }
	cp -R "$(RUN)" "$(TMP)/run"
	"$(APP_BIN)" --snapshot "$(TMP)/snap" --sample "$(TMP)/run"
	mkdir -p $(SHOTS)
	sips -Z 1600 "$(TMP)/snap/0-scanning.png" --out $(SHOTS)/scanning.png >/dev/null
	sips -Z 1600 "$(TMP)/snap/4-run.png" --out $(SHOTS)/processing.png >/dev/null
	rm -rf "$(TMP)"
	@ls -l $(SHOTS)

test-pages:  ## make the test pages in Sample/targets/
	uv run --with pymupdf --with segno python -I scripts/make-test-pages.py

icon:  ## rebuild scripts/AppIcon.icns
	swift scripts/make-icon.swift scripts/AppIcon.icns

clean:  ## remove build products
	rm -rf .build build
