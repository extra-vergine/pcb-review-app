import AppKit
import SwiftUI
import KiCadKit

/// A scripted tour of the app for filming the commercial. Runs only when the
/// environment variable PCBREVIEW_DEMO is set to the path of a .kicad_pcb file.
/// Each step prints "DEMO <epoch seconds> <name>" to stdout so cuts can be found.
@MainActor
final class DemoTour {
    static var current: DemoTour?

    let model: BoardModel
    let viewport: Viewport
    let threeD: ThreeDController
    let boardURL: URL
    private var steps: [(name: String, hold: Double, action: () -> Void)] = []
    private var orbitTimer: Timer?
    private var orbitRate: (dx: CGFloat, dy: CGFloat) = (0, 0)

    static func startIfRequested(model: BoardModel, viewport: Viewport, threeD: ThreeDController) {
        guard current == nil, let path = ProcessInfo.processInfo.environment["PCBREVIEW_DEMO"], !path.isEmpty else { return }
        let tour = DemoTour(model: model, viewport: viewport, threeD: threeD, boardURL: URL(fileURLWithPath: path))
        current = tour
        tour.run()
    }

    init(model: BoardModel, viewport: Viewport, threeD: ThreeDController, boardURL: URL) {
        self.model = model; self.viewport = viewport; self.threeD = threeD; self.boardURL = boardURL
    }

    private func log(_ name: String) {
        print(String(format: "DEMO %.3f %@", Date().timeIntervalSince1970, name))
        fflush(stdout)
    }

    private func placeWindow() {
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }),
              let screen = window.screen ?? NSScreen.main else { return }
        let vf = screen.visibleFrame
        let w: CGFloat = min(2560, vf.width), h: CGFloat = min(1440, vf.height)
        window.setFrame(NSRect(x: vf.minX, y: vf.maxY - h, width: w, height: h), display: true)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        log(String(format: "window %.0f %.0f %.0f %.0f screen %.0f %.0f", window.frame.minX, window.frame.minY, w, h,
                   screen.frame.width, screen.frame.height))
    }

    /// Turns the 3D camera continuously, in points per second of drag.
    private func orbit(_ dx: CGFloat, _ dy: CGFloat = 0) {
        orbitRate = (dx, dy)
        if orbitTimer == nil {
            let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let r = self.orbitRate
                    if r.dx != 0 || r.dy != 0 { self.threeD.orbit(dx: r.dx / 60, dy: r.dy / 60) }
                }
            }
            RunLoop.main.add(t, forMode: .common)
            orbitTimer = t
        }
    }

    private func closeModalPanel() {
        if let panel = NSApp.modalWindow as? NSSavePanel { panel.cancel(nil) } else { NSApp.abortModal() }
    }

    /// Shows the app's real export panel for a format, then closes it after `seconds`.
    private func showExportPanel(_ format: ExportFormat, seconds: Double) {
        let t = Timer(timeInterval: seconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.closeModalPanel() }
        }
        RunLoop.main.add(t, forMode: .common)
        Exporter.export(format, model: model, viewport: viewport)
    }

    private func copperTab(_ name: String) -> ViewTab? {
        model.tabs.first { $0.layerName == name }
    }

    private func componentWithDatasheet() -> String? {
        let fps = model.input?.board.footprints ?? []
        func hasSheet(_ fp: Footprint) -> Bool {
            let d = (fp.properties["Datasheet"] ?? "").trimmingCharacters(in: .whitespaces)
            return !d.isEmpty && d != "~"
        }
        let pick = fps.first { hasSheet($0) && $0.reference.hasPrefix("U") }
            ?? fps.first(where: hasSheet)
            ?? fps.first { $0.reference.hasPrefix("U") } ?? fps.first
        log("inspector-component \(pick?.reference ?? "none")")
        return pick?.reference
    }
    private var savedFab: String?

    private func run() {
        NSCursor.hide()
        steps = [
            ("launch", 3.0, { [self] in placeWindow() }),
            ("open-board", 4.5, { [self] in model.viewMode = .twoD; model.open(boardURL) }),
            ("2d-zoom-in", 2.5, { [self] in viewport.zoom(by: 1.6, at: CGPoint(x: viewport.size.width / 2, y: viewport.size.height / 2)) }),
            ("2d-fit", 1.5, { [self] in model.fitRequest += 1 }),
            ("2d-tab-F.Cu", 2.0, { [self] in if let t = copperTab("F.Cu") { model.tab = t } }),
            ("2d-tab-B.Cu", 2.0, { [self] in if let t = copperTab("B.Cu") { model.tab = t } }),
            ("2d-tab-all", 1.5, { [self] in model.tab = .all }),
            ("3d-home", 6.0, { [self] in
                model.showShadow = false; model.showReflection = false
                model.viewMode = .threeD; threeD.home(animated: true); orbit(40) }),
            ("3d-models-closeup", 5.0, { [self] in threeD.zoom(by: 0.45); orbit(30, 0) }),
            ("3d-expand-layers", 7.0, { [self] in threeD.home(animated: true); model.expandLayers = true; orbit(45, 0) }),
            ("3d-expand-off", 1.5, { [self] in model.expandLayers = false }),
            ("3d-shadow-reflection", 7.0, { [self] in model.showShadow = true; model.showReflection = true; threeD.home(animated: true); orbit(-40, 0) }),
            ("3d-mark-missing", 6.0, { [self] in orbit(25, 0); model.markMissingModels = true }),
            ("3d-mark-missing-off", 1.0, { [self] in model.markMissingModels = false; orbit(0, 0) }),
            ("findings-panel", 3.5, { [self] in
                savedFab = model.fabProfileID; model.fabProfileID = "jlcpcb"
                model.viewMode = .twoD; model.sidePanel = .findings; model.fitRequest += 1 }),
            ("finding-1", 2.0, { [self] in model.stepFinding(by: 1) }),
            ("finding-2", 2.0, { [self] in model.stepFinding(by: 1) }),
            ("finding-3", 2.0, { [self] in model.stepFinding(by: 1) }),
            ("pdf-report", 6.0, { [self] in
                model.selectedFindingID = nil; model.fitRequest += 1
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("Roomy v4 findings.pdf")
                let paper = NSPrintInfo.shared.paperSize
                _ = FindingsReport.write(FindingsReport.content(model: model), to: url,
                                         pageSize: paper.width > 100 ? paper : CGSize(width: 595, height: 842))
                NSWorkspace.shared.open(url) }),
            ("inspector", 5.0, { [self] in
                NSApp.activate(ignoringOtherApps: true)
                model.selectComponent(reference: componentWithDatasheet()); model.sidePanel = .inspector }),
            ("export-usdz", 0.5, { [self] in model.viewMode = .threeD; threeD.home(animated: false); orbit(30, 0) }),
            ("export-usdz-panel", 0.3, { [self] in showExportPanel(.usd, seconds: 3.5) }),
            ("export-glb-panel", 0.3, { [self] in showExportPanel(.glb, seconds: 3.5) }),
            ("end-hero", 8.0, { [self] in
                model.selection = nil; model.showShadow = true; model.showReflection = true
                threeD.home(animated: true); orbit(20, 0) }),
            ("done", 0.5, { [self] in orbit(0, 0); NSCursor.unhide(); if let f = savedFab { model.fabProfileID = f } }),
        ]
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { self.next(0) }
    }

    private func next(_ i: Int) {
        guard i < steps.count else { return }
        let s = steps[i]
        log(s.name)
        s.action()
        // Modal panels block here until they close, so the hold starts after them.
        DispatchQueue.main.asyncAfter(deadline: .now() + s.hold) { self.next(i + 1) }
    }
}
