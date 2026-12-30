import AppKit
import AuraCore
import AuraDevice
import AVFoundation
import SwiftUI

// Layout (docs-dev/ui-design.md): the big view (live picture or the selected page) with the inspector on its right;
// below them the Live tile and the page strip (All / None / Export); the status bar at the bottom.

/// Live camera picture (AVCaptureVideoPreviewLayer).
struct LivePreview: NSViewRepresentable {
    let session: AVCaptureSession

    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspect
        v.layer = layer
        v.wantsLayer = true
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView.layer as? AVCaptureVideoPreviewLayer)?.session = session
    }
}

struct ContentView: View {
    @Bindable var model: AppModel
    @State private var flagsMonitor: Any?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                MainArea(model: model)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.black)
                Divider()
                Group {
                    if model.selection == nil {
                        ScanInspector(model: model)
                    } else {
                        PageInspector(model: model)
                    }
                }
                .frame(width: 300)
                .frame(maxHeight: .infinity)
                .background(.background)
            }
            Divider()
            HStack(spacing: 0) {
                LiveTile(model: model)
                    .frame(width: 104)
                Divider()
                PageStrip(model: model)
            }
            .frame(height: 112)
            .background(.background.secondary)
            StatusBar(model: model)
        }
        .frame(minWidth: 1000, minHeight: 680)
        .background {
            // Space scans from anywhere in the window (also when a page is shown)
            Button("Scan") { Task { await model.scan() } }
                .keyboardShortcut(.space, modifiers: [])
                .disabled(!model.canScan)
                .opacity(0)
        }
        .onAppear {
            // ⌥ held: briefly show the original photo of the selected page
            flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { e in
                model.optionHeld = e.modifierFlags.contains(.option)
                return e
            }
        }
        .onDisappear { if let m = flagsMonitor { NSEvent.removeMonitor(m) } }
        .alert(removalTitle, isPresented: Binding(get: { model.pendingRemoval != nil },
                                                  set: { if !$0 { model.pendingRemoval = nil } })) {
            Button("Remove", role: .destructive) {
                if let ids = model.pendingRemoval { model.removePages(ids) }
                model.pendingRemoval = nil
            }
            Button("Cancel", role: .cancel) { model.pendingRemoval = nil }
        } message: {
            Text("Their images are moved to the Trash. This can't be undone in Aura Scanner.")
        }
    }

    private var removalTitle: String {
        let n = model.pendingRemoval?.count ?? 0
        return n == 1 ? "Remove this page?" : "Remove \(n) pages?"
    }
}

// MARK: - Big view

struct MainArea: View {
    @Bindable var model: AppModel

    var body: some View {
        if model.selection == nil {
            if let s = model.session {
                LivePreview(session: s.session).overlay(alignment: .top) { model.czur.any ? AnyView(czurBanner) : AnyView(liveBanner) }
            } else if let still = model.liveStandIn {
                Image(decorative: still, scale: 1).resizable().aspectRatio(contentMode: .fit)
                    .overlay(alignment: .top) { czurBanner }
            } else if model.czur.any {
                czurBanner
            } else {
                message(title: model.permissionDenied ? "Camera access is off" : model.usbConnected ? "Waiting for the scanner's camera…" : "Scanner not connected",
                        text: model.permissionDenied
                            ? "Turn on Aura Scanner in System Settings › Privacy & Security › Camera."
                            : "Connect the CZUR Aura by USB and switch it to scanner mode (short press on the knob). The live picture appears here when it is ready.")
            }
        } else if let img = model.selectedPreview {
            Image(decorative: img, scale: 1)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .overlay {
                    if model.previewIsOriginal {
                        if model.markingCues, let c = model.selectedCapture {
                            CueEditor(model: model, cues: c.options.cues)
                        } else if model.adjustingFold {
                            FoldEditor(model: model, fold: model.shownFold)
                        }
                    } else {
                        CropEditor(model: model)
                    }
                }
                .padding(16)
        } else {
            ProgressView().controlSize(.small)
        }
    }

    /// The stream gives no picture even after restarting it.
    @ViewBuilder private var liveBanner: some View {
        if let p = model.liveProblem {
            VStack(spacing: 10) {
                Label(p == .black ? "The live picture is black" : "The scanner sends no picture", systemImage: "exclamationmark.triangle.fill")
                    .font(.title3.weight(.semibold))
                Text("Switch the Aura off and on again, then short-press the knob to put it in scanner mode.")
                    .font(.callout).multilineTextAlignment(.center).frame(maxWidth: 400)
            }
            .foregroundStyle(.white)
            .padding(16)
            .background(Color.orange.opacity(0.92), in: RoundedRectangle(cornerRadius: 10))
            .padding(16)
        }
    }

    /// Warning while CZUR's software runs: it can hold the scanner (no picture, no pedal).
    @ViewBuilder private var czurBanner: some View {
        if model.czur.any {
            VStack(spacing: 10) {
                Label(model.czur.appRunning ? "CZUR Scanner is running" : "CZUR's device helper is running",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.title3.weight(.semibold))
                Text(model.czur.appRunning
                     ? "It can hold the scanner, so the live picture or the pedal may not work here. Quit CZUR Scanner to use Aura Scanner."
                     : "CZUR Scanner started it, and it can hold the scanner until it stops. If the live picture does not appear, restart the Mac: the helper does not start again by itself.")
                    .font(.callout).multilineTextAlignment(.center).frame(maxWidth: 400)
                if model.czur.appRunning {
                    Button("Quit CZUR Scanner") { model.quitCZUR() }
                }
            }
            .foregroundStyle(.white)
            .padding(16)
            .background(Color.orange.opacity(0.92), in: RoundedRectangle(cornerRadius: 10))
            .padding(16)
        }
    }

    private func message(title: String, text: String) -> some View {
        VStack(spacing: 8) {
            Text(title).font(.title3.weight(.semibold))
            Text(text).font(.callout).multilineTextAlignment(.center).frame(maxWidth: 380)
        }
        .foregroundStyle(.white.opacity(0.85))
        .padding()
    }
}

// MARK: - Live tile and page strip

struct LiveTile: View {
    @Bindable var model: AppModel

    var body: some View {
        let live = model.selection == nil
        VStack(spacing: 5) {
            ZStack {
                RoundedRectangle(cornerRadius: 4).fill(Color(white: 0.17))
                if let s = model.session {
                    LivePreview(session: s.session).clipShape(RoundedRectangle(cornerRadius: 4))
                } else if let still = model.liveStandIn {
                    Image(decorative: still, scale: 1).resizable().aspectRatio(contentMode: .fill)
                        .frame(width: 76, height: 58).clipShape(RoundedRectangle(cornerRadius: 4))
                } else {
                    Image(systemName: "video.slash").font(.system(size: 20)).foregroundStyle(Color(white: 0.8))
                }
            }
            .frame(width: 76, height: 58)
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(live ? Color.accentColor : Color.secondary.opacity(0.4),
                                                               lineWidth: live ? 3 : 1).padding(-2))
            Text("Live").font(.caption)
        }
        .contentShape(Rectangle())
        .onTapGesture { model.selectNone() }
        .help(model.session == nil ? "Live picture: scanner not connected" : "Live picture")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(model.session == nil ? "Live picture, scanner not connected" : "Live picture")
        .accessibilityAddTraits(live ? [.isButton, .isSelected] : .isButton)
    }
}

struct PageStrip: View {
    @Bindable var model: AppModel
    /// Set by a click on a thumbnail; the arrow keys then belong to the strip.
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 12) {
            ScrollViewReader { strip in
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 12) {
                        if model.pages.isEmpty {
                            Text("Scanned pages appear here.").foregroundStyle(.secondary).padding(.leading, 4)
                        }
                        ForEach(Array(model.pages.enumerated()), id: \.element.id) { i, page in
                            Thumbnail(model: model, page: page, number: i + 1) { focused = true }
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 8)
                }
                // Keep the current page in view. A new scan selects its last page, so its thumbnails show without
                // touching the Mac. Scrolls only as far as needed: not at all when the thumbnail is visible.
                .onChange(of: model.selection) { _, id in
                    if let id { withAnimation { strip.scrollTo(id) } }
                }
            }
            .focusable()
            .focused($focused)
            .focusEffectDisabled()   // the current page already has a frame
            .onKeyPress(keys: [.leftArrow, .rightArrow], phases: [.down, .repeat]) { key in
                guard key.modifiers.isDisjoint(with: [.command, .option, .control, .shift]), model.selection != nil else { return .ignored }
                model.selectNeighbor(key.key == .leftArrow ? -1 : 1)
                return .handled   // also at either end: no beep
            }
            VStack(spacing: 8) {
                HStack(spacing: 6) {
                    Button { model.selectAll() } label: { Text("All").frame(maxWidth: .infinity) }
                        .help("Select all pages")
                    Button { model.selectNone() } label: { Text("None").frame(maxWidth: .infinity) }
                        .help("Clear the selection")
                }
                .disabled(model.pages.isEmpty)
                ExportMenu(model: model)
            }
            .frame(width: 150)
            .padding(.trailing, 12)
        }
    }
}

struct Thumbnail: View {
    @Bindable var model: AppModel
    let page: ScannedPage
    let number: Int
    var clicked: () -> Void = {}

    var body: some View {
        let selected = model.selectedIDs.contains(page.id)
        VStack(spacing: 3) {
            Group {
                if let t = page.thumbnail {
                    Image(decorative: t, scale: 1).resizable().aspectRatio(contentMode: .fit)
                } else {
                    Rectangle().fill(.quaternary).aspectRatio(0.72, contentMode: .fit)
                }
            }
            .frame(maxWidth: 110, maxHeight: 74)
            .overlay {
                if page.excluded {
                    ZStack {
                        Color.black.opacity(0.45)
                        Image(systemName: "xmark").font(.system(size: 22, weight: .bold)).foregroundStyle(.white)
                    }
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 3)
                .stroke(selected ? Color.accentColor : Color.secondary.opacity(0.35), lineWidth: selected ? 3 : 1)
                .padding(selected ? -2 : 0))
            Text("\(number)").font(.caption2).foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        .onTapGesture { model.click(page.id, modifiers: NSEvent.modifierFlags); clicked() }
        .contextMenu { menu }
        .help(page.excluded ? "Page \(number) (excluded from export)" : "Page \(number)")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(page.excluded ? "Page \(number), excluded from export" : "Page \(number)")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { model.click(page.id, modifiers: []) }
    }

    @ViewBuilder private var menu: some View {
        let ids = model.targets(for: page.id)
        let n = ids.count
        let pagesText = n == 1 ? "Page" : "\(n) Pages"
        let allExcluded = model.pages.filter { ids.contains($0.id) }.allSatisfy(\.excluded)
        Button("Copy Adjustments") { model.select(page.id); model.copyAdjustments() }
            .disabled(page.captureID == nil && page.adjustments.isIdentity)
        Button("Paste Adjustments to \(pagesText)") { model.pasteAdjustments(to: ids) }
            .disabled(model.copied == nil)
        Button("Duplicate \(pagesText)") { model.duplicatePages(ids) }
            .disabled(!model.canDuplicate(ids))
        Button("Reveal in Finder") { model.revealInFinder(ids) }
        Divider()
        Button("Move Left") { model.move(page.id, by: -1) }.disabled(number == 1)
        Button("Move Right") { model.move(page.id, by: 1) }.disabled(number == model.pages.count)
        Divider()
        if allExcluded {
            Button("Include \(pagesText) in Export") { model.setExcluded(ids, false) }
        } else {
            Button("Exclude \(pagesText) from Export") { model.setExcluded(ids, true) }
        }
        Button("Remove \(pagesText)…", role: .destructive) { model.pendingRemoval = ids }
    }
}

struct ExportMenu: View {
    @Bindable var model: AppModel

    var body: some View {
        let n = model.exportPages.count
        Menu {
            Section(model.selectedIDs.isEmpty ? "Export all \(n) page\(n == 1 ? "" : "s") as"
                                              : "Export \(n) selected page\(n == 1 ? "" : "s") as") {
                Button("PDF…") { model.exportPDF(ocr: false) }
                Button("PDF with OCR…") { model.exportPDF(ocr: true) }
                Button("PNG…") { model.exportPNGs() }
            }
        } label: {
            Text("Export").fontWeight(.semibold).frame(maxWidth: .infinity)
        }
        .disabled(n == 0 || model.busy)
        .help(model.selectedIDs.isEmpty ? "Export all pages (excluded pages are left out)"
                                        : "Export the selected pages (excluded pages are left out)")
    }
}

// MARK: - Inspector: live picture

struct ScanInspector: View {
    @Bindable var model: AppModel

    var body: some View {
        let waiting = model.waitingForSecondShot
        VStack(alignment: .leading, spacing: 18) {
            Text("Scan options").font(.title3.weight(.semibold))
            Picker("Scan mode:", selection: $model.mode) {
                ForEach(ScanMode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.radioGroup)
            .horizontalRadioGroupLayout()
            .disabled(waiting)

            if waiting {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Shot 1 of 2 taken").font(.callout.weight(.semibold))
                    Text("Move your fingers to other places on the page, then scan again.").font(.callout)
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.orange.opacity(0.6)))
                scanButton(title: "Scan Shot 2")
                Button("Discard Shot 1") { model.discardFirstShot() }
                    .buttonStyle(.link).font(.callout)
                    .disabled(model.busy)
                twoShots.disabled(true)
            } else {
                twoShots
                scanButton(title: "Scan")
            }
            if let w = model.warning {
                Label(w, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 6) {
                Button("Open Earlier Run…") { model.chooseRun() }
                    .disabled(model.busy)
                    .help("Opens the scans of an earlier run with their pages and edits (File › Open Earlier Run…)")
                Button("Show Captures in Finder") { model.showCaptures() }
                    .help("Raw captures (capture-NNN.png), laser frames (laser-NNN.jpg) and processed pages (page-NNN-k.png) of this run")
            }
            .buttonStyle(.link)
            .font(.callout)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var twoShots: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("Two shots per page", isOn: $model.twoShots)
            Text("Takes each page twice: move your fingers between the shots. The second shot fills in what your fingers cover in the first.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 20)
        }
    }

    private func scanButton(title: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { Task { await model.scan() } } label: {
                Text(title).frame(maxWidth: .infinity)
            }
            .controlSize(.large)
            .buttonStyle(.borderedProminent)
            .disabled(!model.canScan)
            Text("You can also press the foot pedal to scan.").font(.caption).foregroundStyle(.secondary)
        }
    }
}

// MARK: - Inspector: scanned page

struct PageInspector: View {
    @Bindable var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Processing").font(.title3.weight(.semibold))
                if let c = model.selectedCapture {
                    scanSection(c)
                    straightenSection(c)
                } else {
                    angleOnly
                }
                adjustSection
                if let c = model.selectedCapture, !c.notes.isEmpty {
                    Text(c.notes.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Button("Copy Adjustments") { model.copyAdjustments() }
                    Text("Select thumbnails and right-click to paste adjustments.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func optionToggle(_ title: String, _ kp: WritableKeyPath<CaptureOptions, Bool>, help: String) -> some View {
        Toggle(title, isOn: Binding(get: { model.selectedCapture?.options[keyPath: kp] ?? false },
                                    set: { v in model.updateCaptureOptions { $0[keyPath: kp] = v } }))
            .help(help)
    }

    private func header(_ title: String, busy: Bool = false) -> some View {
        HStack(spacing: 6) {
            Text(title).font(.headline)
            if busy { ProgressView().controlSize(.mini) }
        }
    }

    @ViewBuilder private func scanSection(_ c: Capture) -> some View {
        let book = c.options.mode == .book, raw = c.options.mode == .raw
        VStack(alignment: .leading, spacing: 8) {
            header(c.title, busy: model.processing.contains(c.id))
            Picker("Process as", selection: Binding(get: { c.options.mode },
                                                    set: { m in model.updateCaptureOptions { $0.mode = m } })) {
                Text("Book").tag(ScanProcessor.Mode.book)
                Text("Single sheet").tag(ScanProcessor.Mode.flat)
                Text("Original").tag(ScanProcessor.Mode.raw)
            }
            .pickerStyle(.radioGroup)
            .horizontalRadioGroupLayout()
            .labelsHidden()
            .help("Original: the photo as taken. Hold ⌥ to briefly show the original.")
            VStack(alignment: .leading, spacing: 4) {
                Text("Page shape")
                Picker("Page shape", selection: Binding(get: { c.options.shape },
                                                        set: { s in model.updateCaptureOptions { $0.shape = s } })) {
                    Text("Automatic").tag(ScanProcessor.PageShape.automatic)
                    Text("Flat").tag(ScanProcessor.PageShape.flat)
                    Text("Curved").tag(ScanProcessor.PageShape.curved)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .help("Automatic: Curved for clearly curved books, else Flat. Flat: square up the paper corners (booklets). Curved: flatten with the laser lines (needs a laser frame).")
                if let s = shapeCaption(c) { caption(s) }
            }
            .disabled(!book || c.laser == nil)
            HStack {
                optionToggle("Split into two pages", \.split, help: "Find the fold and cut the spread there")
                    .disabled(!book)
                Spacer()
                Button(model.adjustingFold ? "Done" : "Adjust Fold…") {
                    model.adjustingFold ? model.stopAdjustingFold() : model.startAdjustingFold()
                }
                .keyboardShortcut(model.adjustingFold ? .cancelAction : nil)
                .help("Move the cut on the original photo")
                .disabled(!book || !c.options.split)
            }
            if model.adjustingFold {
                caption(c.options.fold == nil && c.foundFold == nil && !model.processing.contains(c.id)
                        ? "No clear fold found. Drag the line, or its ends, onto the fold."
                        : "Drag the ends of the line onto the fold, or drag the whole line.")
                    .padding(.leading, 20)
            }
            if c.options.fold != nil {
                Button("Reset Fold to Automatic") { model.setFold(nil) }
                    .help("Forget the fold you placed and find it in the photo")
                    .disabled(!book || !c.options.split)
                    .padding(.leading, 20)
            }
            optionToggle("Remove fingers", \.removeFingers, help: "Paint over fingers at the page edges")
                .disabled(raw)
            Toggle("Use the 2nd shot to remove finger",
                   isOn: Binding(get: { c.second != nil && c.options.useSecondShot },
                                 set: { v in model.updateCaptureOptions { $0.useSecondShot = v } }))
                .help("Use the second photo where the first shows fingers")
                .disabled(c.second == nil || raw)
            if c.second == nil {
                caption("No second shot for this scan.")
            }
            ForEach(c.warnings, id: \.self) { w in
                Label(w, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// What Automatic did with this scan, or why Curved is not possible.
    private func shapeCaption(_ c: Capture) -> String? {
        guard c.options.mode == .book else { return nil }
        if c.laser == nil { return "No laser frame for this scan: Flat is used." }
        guard let s = c.shape, !model.processing.contains(c.id) else { return nil }
        switch c.options.shape {
        case .automatic: return "Used \(s.curved ? "Curved" : "Flat") (\(s.reason))"
        case .curved where !s.curved: return "Used Flat (\(s.reason))"
        default: return nil
        }
    }

    @ViewBuilder private func straightenSection(_ c: Capture) -> some View {
        // text and marked lines correct what the laser flattening leaves; flat pages don't use them
        let curved = c.options.shape == .curved || (c.options.shape == .automatic && c.shape?.curved != false)
        let flattened = c.options.mode == .book && curved && c.laser != nil
        VStack(alignment: .leading, spacing: 8) {
            header("Straighten")
            optionToggle("Straighten text lines", \.straightenText,
                         help: "Curved pages only: after flattening, make the printed text lines straight and level, and the left margin vertical")
                .disabled(!flattened)
            optionToggle("Use marked lines", \.useCues, help: "Curved pages only: straighten along the lines you marked on the photo")
                .disabled(!flattened)
            HStack {
                Button(model.markingCues ? "Done Marking" : "Mark Straight Lines…") {
                    model.markingCues ? model.stopMarking() : model.startMarking()
                }
                .keyboardShortcut(model.markingCues ? .cancelAction : nil)
                .help("Mark lines on the photo that should come out straight (table rules, grids, page edges); useful where there is no text")
                .disabled(!flattened || !c.options.useCues)
                if !c.options.cues.isEmpty {
                    Text("\(c.options.cues.count) marked").font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.leading, 20)
            if model.markingCues {
                caption("Drag on the photo along an edge, rule or row that should be straight. Click a line to select it; click it again to add a bend and drag the points onto the curve. Delete removes the selected line.")
                    .padding(.leading, 20)
            }
            optionToggle("Level the page", \.straighten, help: "Turn the page so the text lines are level")
                .disabled(c.options.mode == .raw)
            slider("Angle", adjustment(\.straightenDegrees), -15...15, "%.1f°")
        }
    }

    private var angleOnly: some View {
        VStack(alignment: .leading, spacing: 8) {
            header("Straighten")
            slider("Angle", adjustment(\.straightenDegrees), -15...15, "%.1f°")
        }
    }

    private var a: PageAdjustments {
        model.selectedIndex.map { model.pages[$0].adjustments } ?? PageAdjustments()
    }

    private func adjustment(_ kp: WritableKeyPath<PageAdjustments, Double>) -> Binding<Double> {
        Binding(get: { a[keyPath: kp] }, set: { v in model.updateAdjustments { $0[keyPath: kp] = v } })
    }

    private func cropBinding(_ edge: Int) -> Binding<Double> {
        // 0 left, 1 top, 2 right, 3 bottom: inset in percent of the page.
        Binding(
            get: {
                let c = a.crop
                return [c.minX, c.minY, 1 - c.maxX, 1 - c.maxY][edge] * 100
            },
            set: { v in model.updateAdjustments { $0.crop = CropEditor.inset($0.crop, edge: edge, to: v / 100) } })
    }

    private var adjustSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Adjust page").font(.headline)
                Spacer()
                Button { model.updateAdjustments { $0.quarterTurns -= 1 } } label: { Image(systemName: "rotate.left") }
                    .help("Turn left")
                Button { model.updateAdjustments { $0.quarterTurns += 1 } } label: { Image(systemName: "rotate.right") }
                    .help("Turn right")
                Button("Reset") { model.updateAdjustments { $0 = PageAdjustments() } }
                    .disabled(a.isIdentity)
            }
            slider("Brightness", adjustment(\.brightness), -0.5...0.5, "%.2f")
            slider("Contrast", adjustment(\.contrast), 0.5...2, "%.2f")
            caption("Crop (inset %)")
            CropSlider(title: "Left", value: cropBinding(0))
            CropSlider(title: "Top", value: cropBinding(1))
            CropSlider(title: "Right", value: cropBinding(2))
            CropSlider(title: "Bottom", value: cropBinding(3))
            Button(role: .destructive) {
                if let id = model.selection { model.pendingRemoval = [id] }
            } label: {
                Text("Remove Page…").foregroundStyle(.red)
            }
            .help("Removes the page and moves its images to the Trash")
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func slider(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, _ fmt: String) -> some View {
        HStack {
            Text(title).frame(width: 72, alignment: .leading)
            Slider(value: value, in: range)
            Text(String(format: fmt, value.wrappedValue)).monospacedDigit().frame(width: 44, alignment: .trailing)
        }
        .font(.callout)
    }
}

/// A crop inset in percent, up to Settings > Maximum crop; further if the crop handles already went beyond it.
private struct CropSlider: View {
    let title: String
    @Binding var value: Double
    @AppStorage(AppModel.cropMaxKey) private var maximum = AppModel.defaultCropMax
    /// The upper end when the drag started: it must not shrink with the value under the pointer.
    @State private var dragUpper: Double?

    var body: some View {
        HStack {
            Text(title).frame(width: 72, alignment: .leading)
            Slider(value: $value, in: 0...(dragUpper ?? AppModel.cropSliderUpper(maximum: maximum, value: value))) { editing in
                dragUpper = editing ? AppModel.cropSliderUpper(maximum: maximum, value: value) : nil
            }
            Text(String(format: "%.0f", value)).monospacedDigit().frame(width: 44, alignment: .trailing)
        }
        .font(.callout)
    }
}

// MARK: - Status bar

struct StatusBar: View {
    let model: AppModel
    var body: some View {
        HStack {
            if model.busy { ProgressView().controlSize(.small) }
            Text(model.status).font(.callout).lineLimit(1)
            Spacer()
            Text("\(model.pages.count) page\(model.pages.count == 1 ? "" : "s")").font(.callout).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(.bar)
    }
}

// MARK: - Crop on the page

/// Dims the part of the page outside the crop; corner and edge handles move a side, dragging inside moves the frame.
struct CropEditor: View {
    @Bindable var model: AppModel
    /// The crop when the current drag started.
    @State private var start: CGRect?

    private var crop: CGRect { model.selectedCrop }

    var body: some View {
        GeometryReader { g in
            let sz = g.size
            let r = CGRect(x: crop.minX * sz.width, y: crop.minY * sz.height,
                           width: crop.width * sz.width, height: crop.height * sz.height)
            ZStack(alignment: .topLeading) {
                Path { p in
                    p.addRect(CGRect(origin: .zero, size: sz))
                    p.addRect(r)
                }
                .fill(Color.black.opacity(0.4), style: FillStyle(eoFill: true))
                .allowsHitTesting(false)
                Rectangle()
                    .stroke(Color.accentColor, lineWidth: 1.5)
                    .contentShape(Rectangle())
                    .frame(width: r.width, height: r.height)
                    .offset(x: r.minX, y: r.minY)
                    .gesture(drag(sz) { s, d in s.offsetBy(dx: d.width, dy: d.height) })
                    .onHover { inside in (inside ? NSCursor.openHand : NSCursor.arrow).set() }
                ForEach(Handle.allCases, id: \.self) { h in
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Color.white)
                        .overlay(RoundedRectangle(cornerRadius: 2).stroke(Color.accentColor, lineWidth: 2))
                        .frame(width: 12, height: 12)
                        .position(h.point(in: r))
                        .gesture(drag(sz) { s, d in h.apply(d, to: s) })
                        .accessibilityLabel("Crop handle \(h)")
                }
            }
        }
    }

    private func drag(_ size: CGSize, _ change: @escaping (CGRect, CGSize) -> CGRect) -> some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { v in
                let s = start ?? crop
                if start == nil { start = s }
                let d = CGSize(width: v.translation.width / max(1, size.width), height: v.translation.height / max(1, size.height))
                model.setCrop(Self.clamped(change(s, d), from: s), final: false)
            }
            .onEnded { _ in
                model.setCrop(crop, final: true)
                start = nil
            }
    }

    /// Smallest crop in each direction, as a fraction of the page.
    static let minSize = 0.1

    /// Keeps the crop inside the page and at least `minSize` in each direction. Settings > Maximum crop limits only the
    /// sliders, not the handles. `start` is the crop when the drag began: the sides that did not move stay put.
    static func clamped(_ r: CGRect, from start: CGRect) -> CGRect {
        // size, not width/maxX: those hide that a side was dragged past the opposite one (negative size)
        if abs(r.size.width - start.width) < 1e-9 && abs(r.size.height - start.height) < 1e-9 {
            // a move: keep the size
            return CGRect(x: min(max(r.origin.x, 0), 1 - start.width), y: min(max(r.origin.y, 0), 1 - start.height),
                          width: start.width, height: start.height)
        }
        let side = { (lo: Double, hi: Double, startLo: Double) -> (Double, Double) in
            abs(lo - startLo) > 1e-9 ? (max(0, min(lo, hi - minSize)), hi) : (lo, min(1, max(hi, lo + minSize)))
        }
        let (l, rt) = side(r.origin.x, r.origin.x + r.size.width, start.minX)
        let (t, b) = side(r.origin.y, r.origin.y + r.size.height, start.minY)
        return CGRect(x: l, y: t, width: rt - l, height: b - t)
    }

    /// The crop with one inset (0 left, 1 top, 2 right, 3 bottom; fraction of the page) changed; the others stay.
    static func inset(_ c: CGRect, edge: Int, to value: Double) -> CGRect {
        var i = [c.minX, c.minY, 1 - c.maxX, 1 - c.maxY]
        i[edge] = max(0, min(value, 1 - i[(edge + 2) % 4] - minSize))
        return CGRect(x: i[0], y: i[1], width: 1 - i[0] - i[2], height: 1 - i[1] - i[3])
    }

    enum Handle: CaseIterable {
        case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left

        func point(in r: CGRect) -> CGPoint {
            switch self {
            case .topLeft: CGPoint(x: r.minX, y: r.minY)
            case .top: CGPoint(x: r.midX, y: r.minY)
            case .topRight: CGPoint(x: r.maxX, y: r.minY)
            case .right: CGPoint(x: r.maxX, y: r.midY)
            case .bottomRight: CGPoint(x: r.maxX, y: r.maxY)
            case .bottom: CGPoint(x: r.midX, y: r.maxY)
            case .bottomLeft: CGPoint(x: r.minX, y: r.maxY)
            case .left: CGPoint(x: r.minX, y: r.midY)
            }
        }

        func apply(_ d: CGSize, to s: CGRect) -> CGRect {
            var l = s.minX, t = s.minY, r = s.maxX, b = s.maxY
            switch self {
            case .topLeft: l += d.width; t += d.height
            case .top: t += d.height
            case .topRight: r += d.width; t += d.height
            case .right: r += d.width
            case .bottomRight: r += d.width; b += d.height
            case .bottom: b += d.height
            case .bottomLeft: l += d.width; b += d.height
            case .left: l += d.width
            }
            return CGRect(x: l, y: t, width: r - l, height: b - t)
        }
    }
}

// MARK: - Marked straight lines on the original photo

/// Drawing: the pointer previews the start point; mouse down pins it, dragging previews the line, mouse up pins the
/// end. Clicking a line selects it (thicker); clicking the selected line adds a bend point; points of the selected
/// line can be dragged; Delete removes the selected line.
struct CueEditor: View {
    @Bindable var model: AppModel
    let cues: [[CGPoint]]

    private enum Drag { case draw(CGPoint), move(line: Int, point: Int), select(Int), none }
    @State private var hover: CGPoint?
    @State private var drag: Drag?
    @State private var draft: (CGPoint, CGPoint)?
    /// The lines while a point is dragged (committed on mouse up).
    @State private var edited: [[CGPoint]]?

    var body: some View {
        GeometryReader { g in
            let sz = g.size
            let lines = edited ?? cues
            let pt = { (p: CGPoint) in CGPoint(x: p.x * sz.width, y: p.y * sz.height) }
            ZStack {
                ForEach(lines.indices, id: \.self) { i in
                    let sel = model.selectedCue == i
                    Path { p in p.addLines(lines[i].map(pt)) }
                        .stroke(Color.orange, style: StrokeStyle(lineWidth: sel ? 5 : 2, lineCap: .round, lineJoin: .round))
                    ForEach(lines[i].indices, id: \.self) { k in
                        Circle()
                            .fill(sel ? Color.white : Color.orange)
                            .overlay(Circle().stroke(Color.orange, lineWidth: sel ? 2 : 0))
                            .frame(width: sel ? 10 : 6, height: sel ? 10 : 6)
                            .position(pt(lines[i][k]))
                    }
                }
                if let (a, b) = draft {
                    Path { p in p.move(to: pt(a)); p.addLine(to: pt(b)) }
                        .stroke(Color.yellow, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    Circle().stroke(Color.yellow, lineWidth: 2).frame(width: 9, height: 9).position(pt(a))
                } else if let h = hover, drag == nil {
                    Circle().stroke(Color.yellow, lineWidth: 2).frame(width: 9, height: 9).position(h)
                }
                // Delete removes the selected line
                Button("Delete Line") { model.deleteSelectedCue() }
                    .keyboardShortcut(.delete, modifiers: [])
                    .disabled(model.selectedCue == nil)
                    .opacity(0)
                    .allowsHitTesting(false)
            }
            .frame(width: sz.width, height: sz.height)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                if case .active(let p) = phase { hover = p } else { hover = nil }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in changed(v, size: sz) }
                    .onEnded { v in ended(v, size: sz) }
            )
            .onHover { inside in (inside ? NSCursor.crosshair : NSCursor.arrow).set() }
        }
    }

    private func norm(_ p: CGPoint, _ sz: CGSize) -> CGPoint {
        CGPoint(x: min(1, max(0, p.x / max(1, sz.width))), y: min(1, max(0, p.y / max(1, sz.height))))
    }

    private func changed(_ v: DragGesture.Value, size sz: CGSize) {
        let pt = { (p: CGPoint) in CGPoint(x: p.x * sz.width, y: p.y * sz.height) }
        if drag == nil {
            let s = v.startLocation
            if let sel = model.selectedCue, cues.indices.contains(sel) {
                if let k = cues[sel].indices.first(where: { pt(cues[sel][$0]).distance(to: s) <= 8 }) {
                    drag = .move(line: sel, point: k); edited = cues
                } else if let seg = Self.nearestSegment(cues[sel].map(pt), to: s), seg.distance <= 7 {
                    var e = cues
                    e[sel].insert(norm(s, sz), at: seg.index + 1)
                    edited = e
                    drag = .move(line: sel, point: seg.index + 1)
                }
            }
            if drag == nil {
                if let i = cues.indices.first(where: { (Self.nearestSegment(cues[$0].map(pt), to: s)?.distance ?? .infinity) <= 7 }) {
                    drag = .select(i)
                } else {
                    drag = .draw(norm(s, sz))
                }
            }
        }
        switch drag {
        case .draw(let a): draft = (a, norm(v.location, sz))
        case .move(let line, let point): edited?[line][point] = norm(v.location, sz)
        default: break
        }
    }

    private func ended(_ v: DragGesture.Value, size sz: CGSize) {
        let moved = v.startLocation.distance(to: v.location)
        switch drag {
        case .draw(let a):
            if moved >= 6 {
                model.setCues(cues + [[a, norm(v.location, sz)]])
                model.selectedCue = cues.count
            } else {
                model.selectedCue = nil
            }
        case .move:
            if let e = edited { model.setCues(e) }
        case .select(let i):
            model.selectedCue = i
        default: break
        }
        drag = nil; draft = nil; edited = nil
    }

    /// The segment of a polyline nearest to a point: its start index and the distance.
    static func nearestSegment(_ line: [CGPoint], to p: CGPoint) -> (index: Int, distance: CGFloat)? {
        guard line.count >= 2 else { return nil }
        var best: (Int, CGFloat)?
        for i in 0..<(line.count - 1) {
            let a = line[i], b = line[i + 1]
            let ab = CGPoint(x: b.x - a.x, y: b.y - a.y), ap = CGPoint(x: p.x - a.x, y: p.y - a.y)
            let len2 = ab.x * ab.x + ab.y * ab.y
            let t = len2 == 0 ? 0 : min(1, max(0, (ap.x * ab.x + ap.y * ab.y) / len2))
            let q = CGPoint(x: a.x + t * ab.x, y: a.y + t * ab.y)
            let d = q.distance(to: p)
            if best == nil || d < best!.1 { best = (i, d) }
        }
        return best.map { (index: $0.0, distance: $0.1) }
    }
}

extension CGPoint {
    func distance(to p: CGPoint) -> CGFloat { hypot(x - p.x, y - p.y) }
}

// MARK: - Fold on the original photo

/// The fold as a line: drag an end, or the line itself to move both. The pages are cut again on mouse up.
struct FoldEditor: View {
    @Bindable var model: AppModel
    let fold: [CGPoint]
    /// The fold while it is dragged.
    @State private var edited: [CGPoint]?
    /// What is dragged: an end (0, 1) or the whole line (2).
    @State private var grabbed: Int?

    var body: some View {
        GeometryReader { g in
            let sz = g.size
            let line = (edited ?? fold).map { CGPoint(x: $0.x * sz.width, y: $0.y * sz.height) }
            ZStack {
                if line.count == 2 {
                    Path { p in p.addLines(line) }.stroke(Color.accentColor, lineWidth: 2)
                    ForEach(0..<2, id: \.self) { k in
                        Circle().fill(Color.white).overlay(Circle().stroke(Color.accentColor, lineWidth: 2))
                            .frame(width: 12, height: 12).position(line[k])
                            .accessibilityLabel(k == 0 ? "Top of the fold" : "Bottom of the fold")
                    }
                }
            }
            .frame(width: sz.width, height: sz.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1)
                .onChanged { v in
                    if grabbed == nil { grabbed = Self.grab(fold.map { CGPoint(x: $0.x * sz.width, y: $0.y * sz.height) }, at: v.startLocation) }
                    if let k = grabbed {
                        edited = Self.moved(fold, k, by: CGSize(width: v.translation.width / max(1, sz.width),
                                                                height: v.translation.height / max(1, sz.height)))
                    }
                }
                .onEnded { _ in
                    if let e = edited { model.setFold(e) }
                    edited = nil; grabbed = nil
                })
        }
    }

    /// The part of the line (view points) under the pointer: an end within 14 pt, else the line within 8 pt.
    static func grab(_ line: [CGPoint], at p: CGPoint) -> Int? {
        guard line.count == 2 else { return nil }
        let k = line[0].distance(to: p) <= line[1].distance(to: p) ? 0 : 1
        if line[k].distance(to: p) <= 14 { return k }
        return (CueEditor.nearestSegment(line, to: p)?.distance ?? .infinity) <= 8 ? 2 : nil
    }

    /// The fold (fractions) with one end or the whole line moved, inside the photo.
    static func moved(_ f: [CGPoint], _ part: Int, by d: CGSize) -> [CGPoint] {
        guard f.count == 2 else { return f }
        return f.indices.map { k in
            guard part == 2 || part == k else { return f[k] }
            return CGPoint(x: min(1, max(0, f[k].x + d.width)), y: min(1, max(0, f[k].y + d.height)))
        }
    }
}

// MARK: - Settings window (Aura Scanner › Settings…)

struct SettingsView: View {
    @AppStorage(AppModel.autoTrashKey) private var autoTrash = false
    @AppStorage(AppModel.autoTrashDaysKey) private var days = 30
    @AppStorage(AppModel.ocrLanguagesKey) private var languages = AppModel.defaultOCRLanguages

    @AppStorage(AppModel.cropMaxKey) private var cropMax = AppModel.defaultCropMax

    private func languageBinding(_ code: String) -> Binding<Bool> {
        Binding(
            get: { languages.split(separator: ",").contains(Substring(code)) },
            set: { on in
                var set = languages.split(separator: ",").map(String.init).filter { $0 != code }
                if on { set.append(code) }
                if set.isEmpty { return }   // keep at least one language
                languages = AppModel.ocrChoices.map(\.code).filter(set.contains).joined(separator: ",")
            })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Toggle("Automatically move past captures to the Trash after", isOn: $autoTrash)
                TextField("Days", value: $days, format: .number)
                    .labelsHidden()
                    .frame(width: 48)
                    .multilineTextAlignment(.trailing)
                    .disabled(!autoTrash)
                    .onChange(of: days) { _, d in if d < 1 { days = 1 } }
                Text("days")
            }
            Text("Checked each time Aura Scanner opens. Runs older than this move to the Trash, where you can still restore them.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 20)
            Divider().padding(.vertical, 10)
            HStack(spacing: 6) {
                Text("Maximum crop on each side:")
                TextField("Maximum crop", value: $cropMax, format: .number)
                    .labelsHidden()
                    .frame(width: 48)
                    .multilineTextAlignment(.trailing)
                    .onChange(of: cropMax) { _, v in cropMax = AppModel.clampedCropMax(v) }
                Text("%")
            }
            Text("The range of the crop sliders, 5 to 90 %. A lower maximum makes small crops easier to set. The crop handles on the page are not limited.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Divider().padding(.vertical, 10)
            Text("Text recognition languages").font(.headline)
            LazyVGrid(columns: [GridItem(.fixed(200), alignment: .leading), GridItem(.fixed(200), alignment: .leading)],
                      alignment: .leading, spacing: 8) {
                ForEach(AppModel.ocrChoices, id: \.code) { lang in
                    Toggle(lang.name, isOn: languageBinding(lang.code))
                }
            }
            .padding(.vertical, 4)
            Text("Used by Export › PDF with OCR. Check only the languages your documents use: fewer languages recognize text faster and more accurately. At least one stays checked.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .frame(width: 560, alignment: .leading)
    }
}
