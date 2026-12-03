import AppKit
import AuraCore
import AuraDevice
import AVFoundation
import SwiftUI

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
    /// Show the live picture (true) or the selected page (false).
    @State private var showLive = true

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                mainArea
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.black)
                Divider()
                Sidebar(model: model, showLive: $showLive)
                    .frame(width: 280)
            }
            Divider()
            PageStrip(model: model, showLive: $showLive)
                .frame(height: 132)
            StatusBar(model: model)
        }
        .frame(minWidth: 900, minHeight: 620)
        .onChange(of: model.selection) { _, new in if new != nil { showLive = false } }
    }

    @ViewBuilder private var mainArea: some View {
        if let s = model.session, showLive || model.selection == nil {
            LivePreview(session: s.session)
        } else if model.selection == nil {
            placeholder(model.permissionDenied ? "Camera access is off" : "No scanner camera", system: "camera")
        } else if let img = model.selectedPreview {
            Image(decorative: img, scale: 1)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .overlay { CropOverlay(crop: model.selectedCrop) }
                .overlay {
                    if model.previewIsOriginal, let c = model.selectedCapture {
                        CueOverlay(cues: c.options.cues, pending: model.pendingCue, marking: model.markingCues) { model.addCuePoint($0) }
                    }
                }
                .padding(12)
        } else {
            placeholder("No page selected", system: "doc")
        }
    }

    private func placeholder(_ text: String, system: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: system).font(.system(size: 42)).foregroundStyle(.secondary)
            Text(text).foregroundStyle(.secondary)
        }
    }
}

struct Sidebar: View {
    @Bindable var model: AppModel
    @Binding var showLive: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                GroupBox("Scanner") {
                    VStack(alignment: .leading, spacing: 6) {
                        Label(model.usbConnected ? "Aura connected" : "Aura not connected",
                              systemImage: model.usbConnected ? "checkmark.circle.fill" : "xmark.circle")
                            .foregroundStyle(model.usbConnected ? .green : .secondary)
                        if let name = model.cameraName {
                            Text("\(name): \(model.formatText)").font(.caption).foregroundStyle(.secondary)
                        }
                        Text(model.pedalPresses == 0 ? "Foot pedal: press to scan" : "Foot pedal: \(model.pedalPresses) press\(model.pedalPresses == 1 ? "" : "es")").font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                GroupBox("Scan") {
                    VStack(alignment: .leading, spacing: 10) {
                        Picker("Mode", selection: $model.mode) {
                            ForEach(ScanMode.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        Text(model.mode == .book
                             ? "Open book on the black mat, spine under the middle line."
                             : "Sheets on the black mat, one at a time or several.")
                            .font(.caption).foregroundStyle(.secondary)
                        Button {
                            showLive = true
                            Task { await model.scan() }
                        } label: {
                            Label("Scan", systemImage: "camera.shutter.button").frame(maxWidth: .infinity)
                        }
                        .controlSize(.large)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.space, modifiers: [])
                        .disabled(model.session == nil || model.busy)
                        if let w = model.warning {
                            Label(w, systemImage: "exclamationmark.triangle.fill")
                                .font(.callout).foregroundStyle(.orange)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Toggle("Remove fingers", isOn: $model.removeFingers)
                        Toggle("Two shots per page (move fingers)", isOn: $model.twoShots)
                            .help("Scan each page twice with your fingers in different places; the second shot fills in what the fingers cover.")
                        if model.waitingForSecondShot {
                            Text("Move your fingers, then scan again for shot 2.").font(.caption).foregroundStyle(.orange)
                        }
                        Toggle("Show live picture", isOn: $showLive)
                        Button("Open Earlier Run…") { model.chooseRun() }
                            .buttonStyle(.link).font(.caption)
                            .disabled(model.busy)
                            .help("Opens the scans of an earlier run with their pages and edits (File > Open Recent Run)")
                        Button("Show Captures in Finder") { model.showCaptures() }
                            .buttonStyle(.link).font(.caption)
                            .help("Raw captures (capture-NNN.png), laser frames (laser-NNN.jpg) and processed pages (page-NNN-k.png) of this run")
                    }
                }

                if model.selectedCapture != nil {
                    ProcessPanel(model: model)
                }
                if model.selectedIndex != nil {
                    AdjustPanel(model: model)
                }

                GroupBox("Export") {
                    VStack(alignment: .leading, spacing: 8) {
                        Toggle("Recognize text (OCR)", isOn: $model.ocr)
                        HStack {
                            Button("PDF…") { model.exportPDF() }
                            Button("PNG…") { model.exportPNGs() }
                        }
                        .disabled(model.pages.isEmpty || model.busy)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(12)
        }
    }
}

/// How the selected page's capture is processed; changing anything processes the raw photos again.
struct ProcessPanel: View {
    @Bindable var model: AppModel

    private func toggle(_ title: String, _ kp: WritableKeyPath<CaptureOptions, Bool>, help: String) -> some View {
        Toggle(title, isOn: Binding(get: { model.selectedCapture?.options[keyPath: kp] ?? false },
                                    set: { v in model.updateCaptureOptions { $0[keyPath: kp] = v } }))
            .help(help)
    }

    var body: some View {
        if let c = model.selectedCapture {
            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    Picker("Process as", selection: Binding(get: { c.options.mode },
                                                            set: { m in model.updateCaptureOptions { $0.mode = m } })) {
                        Text("Book").tag(ScanProcessor.Mode.book)
                        Text("Single sheet").tag(ScanProcessor.Mode.flat)
                        Text("Photo as taken").tag(ScanProcessor.Mode.raw)
                    }
                    if c.options.mode == .book {
                        toggle("Flatten curved pages", \.flatten, help: "Use the laser lines to unroll the curved pages")
                            .disabled(c.laser == nil)
                        toggle("Straighten text lines", \.straightenText, help: "After flattening, make the printed text lines straight and level, and the left margin vertical")
                            .disabled(c.laser == nil || !c.options.flatten)
                        toggle("Split into two pages", \.split, help: "Cut the spread at the gutter")
                    }
                    if c.options.mode != .raw {
                        toggle("Remove fingers", \.removeFingers, help: "Paint over fingers at the page edges")
                        toggle("Straighten", \.straighten, help: "Turn the page so the text lines are level")
                        if c.second != nil {
                            toggle("Fill fingers from 2nd shot", \.useSecondShot, help: "Use the second photo where the first shows fingers")
                        }
                    }
                    if c.options.mode == .book && c.laser == nil {
                        Text("No laser frame for this scan: pages are not flattened.").font(.caption).foregroundStyle(.secondary)
                    }
                    if c.options.mode == .book && c.options.flatten && c.laser != nil {
                        if model.markingCues {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Click points exactly on an edge, rule or row that should be straight (3 or more where it curves; keep each line on one page), then Finish Line.")
                                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                HStack {
                                    Button("Finish Line") { model.finishCue() }
                                        .keyboardShortcut(.return, modifiers: [])
                                        .disabled(model.pendingCue.count < 2)
                                    Button("Undo") { model.removeLastCue() }
                                        .keyboardShortcut("z", modifiers: .command)
                                        .disabled(model.pendingCue.isEmpty && c.options.cues.isEmpty)
                                }
                                HStack {
                                    Button("Clear All") { model.clearCues() }.disabled(c.options.cues.isEmpty && model.pendingCue.isEmpty)
                                    Spacer()
                                    Button("Done") { model.stopMarking() }.keyboardShortcut(.escape, modifiers: [])
                                }
                            }
                        } else {
                            HStack {
                                Button("Mark Straight Lines…") { model.startMarking() }
                                    .help("Mark lines on the photo that should come out straight (table rules, grids, page edges); useful where there is no text")
                                if !c.options.cues.isEmpty {
                                    Text("\(c.options.cues.count) marked").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    Toggle("Show original photo", isOn: $model.showOriginal)
                        .disabled(model.markingCues)
                    ForEach(c.warnings, id: \.self) { w in
                        Label(w, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !c.notes.isEmpty {
                        Text(c.notes.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } label: {
                HStack {
                    Text("Scan \(c.number)")
                    if model.processing.contains(c.id) { ProgressView().controlSize(.mini) }
                }
            }
        }
    }
}

struct AdjustPanel: View {
    @Bindable var model: AppModel

    private var a: PageAdjustments {
        model.selectedIndex.map { model.pages[$0].adjustments } ?? PageAdjustments()
    }

    private func binding(_ kp: WritableKeyPath<PageAdjustments, Double>) -> Binding<Double> {
        Binding(get: { a[keyPath: kp] }, set: { v in model.updateAdjustments { $0[keyPath: kp] = v } })
    }

    private func cropBinding(_ edge: Int) -> Binding<Double> {
        // 0 left, 1 top, 2 right, 3 bottom: inset in percent of the page.
        Binding(
            get: {
                let c = a.crop
                return [c.minX, c.minY, 1 - c.maxX, 1 - c.maxY][edge] * 100
            },
            set: { v in
                model.updateAdjustments { adj in
                    var l = adj.crop.minX, t = adj.crop.minY, r = 1 - adj.crop.maxX, b = 1 - adj.crop.maxY
                    let f = min(max(v / 100, 0), 0.45)
                    switch edge { case 0: l = f; case 1: t = f; case 2: r = f; default: b = f }
                    adj.crop = CGRect(x: l, y: t, width: 1 - l - r, height: 1 - t - b)
                }
            })
    }

    var body: some View {
        GroupBox("Adjust page") {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Button { model.updateAdjustments { $0.quarterTurns -= 1 } } label: { Image(systemName: "rotate.left") }
                        .help("Turn left")
                    Button { model.updateAdjustments { $0.quarterTurns += 1 } } label: { Image(systemName: "rotate.right") }
                        .help("Turn right")
                    Spacer()
                    Button("Reset") { model.updateAdjustments { $0 = PageAdjustments() } }
                        .disabled(a.isIdentity)
                }
                slider("Straighten", binding(\.straightenDegrees), -15...15, "%.1f°")
                slider("Brightness", binding(\.brightness), -0.5...0.5, "%.2f")
                slider("Contrast", binding(\.contrast), 0.5...2, "%.2f")
                Text("Crop (inset %)").font(.caption).foregroundStyle(.secondary)
                slider("Left", cropBinding(0), 0...45, "%.0f")
                slider("Top", cropBinding(1), 0...45, "%.0f")
                slider("Right", cropBinding(2), 0...45, "%.0f")
                slider("Bottom", cropBinding(3), 0...45, "%.0f")
                Button(role: .destructive) { model.deleteSelected() } label: {
                    Label("Remove page", systemImage: "trash")
                }
                .keyboardShortcut(.delete, modifiers: [])
            }
        }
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

struct PageStrip: View {
    @Bindable var model: AppModel
    @Binding var showLive: Bool

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 10) {
                if model.pages.isEmpty {
                    Text("Scanned pages appear here.").foregroundStyle(.secondary).padding(.leading, 12)
                }
                ForEach(Array(model.pages.enumerated()), id: \.element.id) { i, page in
                    VStack(spacing: 4) {
                        Group {
                            if let t = page.thumbnail {
                                Image(decorative: t, scale: 1).resizable().aspectRatio(contentMode: .fit)
                            } else {
                                Rectangle().fill(.quaternary)
                            }
                        }
                        .frame(width: 120, height: 90)
                        .overlay(RoundedRectangle(cornerRadius: 3)
                            .stroke(model.selection == page.id ? Color.accentColor : .clear, lineWidth: 3))
                        Text("\(i + 1)").font(.caption).foregroundStyle(.secondary)
                    }
                    .onTapGesture { model.select(page.id); showLive = false }
                    .contextMenu {
                        Button("Move Left") { model.move(page.id, by: -1) }
                        Button("Move Right") { model.move(page.id, by: 1) }
                        Button("Remove Page", role: .destructive) { model.select(page.id); model.deleteSelected() }
                    }
                }
            }
            .padding(.vertical, 10)
            .padding(.horizontal, 6)
        }
    }
}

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
        .padding(.vertical, 6)
        .background(.bar)
    }
}

/// Dims the part of the page outside the crop and outlines what is kept.
struct CropOverlay: View {
    let crop: CGRect
    var body: some View {
        GeometryReader { g in
            let r = CGRect(x: crop.minX * g.size.width, y: crop.minY * g.size.height,
                           width: crop.width * g.size.width, height: crop.height * g.size.height)
            if r.size != g.size {
                Path { p in
                    p.addRect(CGRect(origin: .zero, size: g.size))
                    p.addRect(r)
                }
                .fill(Color.black.opacity(0.45), style: FillStyle(eoFill: true))
                Rectangle().path(in: r).stroke(Color.accentColor, lineWidth: 1.5)
            }
        }
        .allowsHitTesting(false)
    }
}

/// Marked straight lines on the original photo; while marking, clicks add points to the pending line.
struct CueOverlay: View {
    let cues: [[CGPoint]]
    let pending: [CGPoint]
    let marking: Bool
    let add: (CGPoint) -> Void

    var body: some View {
        GeometryReader { g in
            let sz = g.size
            let pt = { (p: CGPoint) in CGPoint(x: p.x * sz.width, y: p.y * sz.height) }
            ZStack {
                ForEach(cues.indices, id: \.self) { i in
                    Path { p in p.addLines(cues[i].map(pt)) }.stroke(Color.orange, lineWidth: 2)
                    ForEach(cues[i].indices, id: \.self) { k in
                        Circle().fill(Color.orange).frame(width: 6, height: 6).position(pt(cues[i][k]))
                    }
                }
                if !pending.isEmpty {
                    Path { p in p.addLines(pending.map(pt)) }.stroke(Color.yellow, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    ForEach(pending.indices, id: \.self) { k in
                        Circle().stroke(Color.yellow, lineWidth: 2).frame(width: 9, height: 9).position(pt(pending[k]))
                    }
                }
                if marking {
                    Rectangle().fill(Color.clear).contentShape(Rectangle())
                        .onTapGesture(coordinateSpace: .local) { loc in
                            add(CGPoint(x: loc.x / max(1, sz.width), y: loc.y / max(1, sz.height)))
                        }
                }
            }
            .frame(width: sz.width, height: sz.height)
        }
        .allowsHitTesting(marking)
    }
}
