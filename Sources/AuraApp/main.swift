import AppKit
import AuraCore
import SwiftUI

struct AuraScannerApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        Window("Aura Scanner", id: "main") {
            ContentView(model: model)
                .task { model.start() }
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Run") { model.newRun() }
                    .keyboardShortcut("n")
                    .disabled(model.busy)
                Button("Open Earlier Run…") { model.chooseRun() }
                    .keyboardShortcut("o")
                    .disabled(model.busy)
                RecentRunsMenu(model: model)
            }
            CommandGroup(after: .pasteboard) {
                Divider()
                Button("Copy Adjustments") { model.copyAdjustments() }
                    .keyboardShortcut("c", modifiers: [.command, .shift])
                    .disabled(model.selection == nil)
                Button("Paste Adjustments") { model.pasteAdjustments(to: model.selectedPages.map(\.id)) }
                    .keyboardShortcut("v", modifiers: [.command, .shift])
                    .disabled(!model.canPaste)
                Button(model.selectedIDs.count > 1 ? "Duplicate \(model.selectedIDs.count) Pages" : "Duplicate Page") {
                    model.duplicatePages(model.selectedPages.map(\.id))
                }
                .keyboardShortcut("d")
                .disabled(!model.canDuplicate(model.selectedPages.map(\.id)))
            }
            CommandGroup(after: .toolbar) {   // View menu
                Button("Reveal in Finder") { model.revealInFinder(model.selectedPages.map(\.id)) }
                    .disabled(model.selectedIDs.isEmpty)
                Divider()
            }
        }
        Settings {
            SettingsView()
        }
    }
}

/// File > Open Recent Run. A view of its own so it follows `model.recentRuns`: a `Commands` body read directly
/// is not redrawn when the list changes (bug found 2026-12-07: new runs showed only after a relaunch).
struct RecentRunsMenu: View {
    let model: AppModel

    var body: some View {
        Menu("Open Recent Run") {
            ForEach(model.recentRuns.prefix(12)) { r in
                Button(r.title) { model.openRun(r.url) }
            }
        }
        .disabled(model.busy || model.recentRuns.isEmpty)
    }
}

// Test mode without camera permission or a scanner:
//   AuraScanner --snapshot <dir> [--sample <folder of page images>]
// renders the window (empty, and with the sample pages loaded) to PNG files and exits.
let args = CommandLine.arguments
if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
    let dir = URL(fileURLWithPath: args[i + 1])
    let sample = args.firstIndex(of: "--sample").flatMap { $0 + 1 < args.count ? URL(fileURLWithPath: args[$0 + 1]) : nil }
    MainActor.assumeIsolated {
        Snapshot.run(to: dir, sample: sample)
    }
    exit(0)
}
AuraScannerApp.main()
