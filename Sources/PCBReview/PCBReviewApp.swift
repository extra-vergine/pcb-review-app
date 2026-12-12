import AppKit
import SwiftUI
import UniformTypeIdentifiers
import KiCadKit

@main
struct PCBReviewApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    // Each window (or tab) has its own board; the menus use these only while no board window is focused.
    @StateObject private var idleModel = BoardModel()
    @StateObject private var idleViewport = Viewport()
    @StateObject private var idleThreeD = ThreeDController()

    var body: some Scene {
        WindowGroup("PCB Review", id: BoardTabs.windowID) {
            BoardWindow()
        }
        .commands {
            AppCommands(idleModel: idleModel, idleViewport: idleViewport, idleThreeD: idleThreeD)
        }
        Settings {
            SettingsView()
        }
    }
}

/// One board window or tab, with its own board, view and 3D scene.
struct BoardWindow: View {
    @StateObject private var model = BoardModel()
    @StateObject private var viewport = Viewport()
    @StateObject private var threeD = ThreeDController()
    @State private var windowBox = WindowBox()
    /// The board this window was opened for, if any; until it is loaded the window shows a
    /// plain loading view instead of the welcome picture.
    @State private var incoming: URL?

    init() {
        _incoming = State(initialValue: BoardTabs.pendingURL)
    }

    var body: some View {
        ContentView(showWelcome: incoming == nil)
            .environmentObject(model)
            .environmentObject(viewport)
            .environmentObject(threeD)
            .focusedSceneObject(model)
            .focusedSceneObject(viewport)
            .focusedSceneObject(threeD)
            .frame(minWidth: 900, minHeight: 560)
            .background(WindowReader(box: windowBox) { BoardTabs.attach($0) })
            .onAppear {
                if let url = incoming ?? BoardTabs.pendingURL {
                    BoardTabs.pendingURL = nil
                    // Load on the next turn of the run loop, so the new window or tab is in
                    // place at its final size before the board is read.
                    DispatchQueue.main.async {
                        model.open(url)
                        incoming = nil
                    }
                } else if !BoardTabs.launchArgumentUsed {
                    // `swift run PCBReview path/to/board.kicad_pcb` opens that board in the first window.
                    BoardTabs.launchArgumentUsed = true
                    let args = CommandLine.arguments.dropFirst().filter { $0.hasSuffix(".kicad_pcb") }
                    if let path = args.first { model.open(URL(fileURLWithPath: path)) }
                }
            }
    }
}

/// Opening boards in new windows and tabs.
@MainActor
enum BoardTabs {
    static let windowID = "board"
    /// A board for the next window that opens.
    static var pendingURL: URL?
    /// The window the next window joins as a tab.
    static weak var tabHost: NSWindow?
    static var launchArgumentUsed = false

    static func attach(_ window: NSWindow) {
        guard let host = tabHost, host !== window else { return }
        tabHost = nil
        // The tab takes the frame of the window it joins, so the window keeps its size and place.
        let frame = host.frame
        window.setFrame(frame, display: false)
        host.addTabbedWindow(window, ordered: .above)
        window.setFrame(frame, display: true)
        window.makeKeyAndOrderFront(nil)
        holdFrame(frame, of: window)
    }

    /// SwiftUI gives a new window its default size once more on its first layouts, and the
    /// whole tab group follows it. Each such resize is undone at once, inside the resize
    /// itself, so it never reaches the screen. A resize by the user ends the hold.
    private static func holdFrame(_ frame: NSRect, of window: NSWindow) {
        let hold = FrameHold(window: window, frame: frame)
        holds.append(hold)
        // Long enough for the board to load and the first layouts to settle.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            hold.stop()
            holds.removeAll { $0 === hold }
        }
    }

    private static var holds: [FrameHold] = []

    /// ⌘← and ⌘→ switch to the tab on the left or right, wrapping at the ends; in a text
    /// field they keep moving the cursor as usual.
    static func installTabKeys() {
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
            guard mods == .command, event.keyCode == 123 || event.keyCode == 124,
                  let window = NSApp.keyWindow, !(window.firstResponder is NSText),
                  let tabs = window.tabbedWindows, tabs.count > 1,
                  let i = tabs.firstIndex(where: { $0 === window }) else { return event }
            let next = tabs[(i + (event.keyCode == 124 ? 1 : tabs.count - 1)) % tabs.count]
            next.makeKeyAndOrderFront(nil)
            return nil
        }
    }
}

/// Undoes every resize of a window that the user did not make, while it is active.
@MainActor
final class FrameHold: NSObject {
    private weak var window: NSWindow?
    private let frame: NSRect
    private var restoring = false

    init(window: NSWindow, frame: NSRect) {
        self.window = window
        self.frame = frame
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(didResize(_:)),
                                               name: NSWindow.didResizeNotification, object: window)
    }

    @objc private func didResize(_ note: Notification) {
        guard let window, !restoring, window.frame != frame else { return }
        if window.inLiveResize { stop(); return }
        restoring = true
        window.setFrame(frame, display: true)
        restoring = false
    }

    func stop() {
        NotificationCenter.default.removeObserver(self)
    }
}

/// Keeps the window a view is in, so key handling can stay with its own window.
final class WindowBox {
    weak var window: NSWindow?
}

struct WindowReader: NSViewRepresentable {
    let box: WindowBox
    var onWindow: (NSWindow) -> Void = { _ in }

    func makeNSView(context: Context) -> NSView {
        let view = ReaderView()
        view.box = box
        view.onWindow = onWindow
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    final class ReaderView: NSView {
        var box: WindowBox?
        var onWindow: (NSWindow) -> Void = { _ in }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            box?.window = window
            onWindow(window)
        }
    }
}

/// The menus act on the focused window's board.
struct AppCommands: Commands {
    let idleModel: BoardModel
    let idleViewport: Viewport
    let idleThreeD: ThreeDController
    @FocusedObject private var focusedModel: BoardModel?
    @FocusedObject private var focusedViewport: Viewport?
    @FocusedObject private var focusedThreeD: ThreeDController?
    @Environment(\.openWindow) private var openWindow
    @ObservedObject private var recents = RecentBoards.shared

    private var model: BoardModel { focusedModel ?? idleModel }
    private var viewport: Viewport { focusedViewport ?? idleViewport }
    private var threeD: ThreeDController { focusedThreeD ?? idleThreeD }

    /// Opens a board in this window when it is empty, otherwise in a new tab.
    private func openBoard() {
        guard let url = BoardModel.chooseBoardFile() else { return }
        openBoard(url)
    }

    private func openBoard(_ url: URL) {
        if let m = focusedModel, m.input == nil {
            m.open(url)
        } else {
            BoardTabs.pendingURL = url
            BoardTabs.tabHost = focusedModel == nil ? nil : NSApp.keyWindow
            openWindow(id: BoardTabs.windowID)
        }
    }

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About PCB Review") {
                NSApp.orderFrontStandardAboutPanel(options: [
                    .applicationName: "PCB Review",
                    .applicationVersion: "0.4",
                    NSApplication.AboutPanelOptionKey(rawValue: "Copyright"): "© René Nessler",
                ])
            }
        }
        CommandGroup(replacing: .newItem) {
            Button("New Window") { openWindow(id: BoardTabs.windowID) }
                .keyboardShortcut("n")
            Button("New Tab") {
                BoardTabs.tabHost = NSApp.keyWindow
                openWindow(id: BoardTabs.windowID)
            }
            .keyboardShortcut("t")
            Divider()
            Button("Open Board…") { openBoard() }
                .keyboardShortcut("o")
            Menu("Open Recent") {
                ForEach(recents.urls, id: \.self) { url in
                    Button(recents.title(for: url)) {
                        if FileManager.default.fileExists(atPath: url.path) {
                            openBoard(url)
                        } else {
                            recents.remove(url)
                        }
                    }
                }
                if !recents.urls.isEmpty { Divider() }
                Button("Clear Menu") { recents.clear() }
                    .disabled(recents.urls.isEmpty)
            }
        }
        CommandGroup(replacing: .saveItem) {
            Button(model.input == nil ? "Close" : "Close Board") {
                // ⌘W closes the board in the board window; other windows (Settings) close as usual.
                if model.input != nil, let w = NSApp.keyWindow, w.title == model.windowTitle {
                    model.close()
                } else {
                    NSApp.keyWindow?.performClose(nil)
                }
            }
            .keyboardShortcut("w")
        }
        CommandGroup(replacing: .importExport) {
            Menu("Export") {
                ForEach(ExportFormat.allCases) { format in
                    Button(format.menuTitle) { Exporter.export(format, model: model, viewport: viewport) }
                }
            }
            .disabled(model.input == nil)
        }
        CommandGroup(replacing: .printItem) {
            Button("Page Setup…") { Exporter.pageSetup(model: model) }
                .keyboardShortcut("p", modifiers: [.command, .shift])
            Button("Print…") { Exporter.print(model: model, viewport: viewport) }
                .keyboardShortcut("p")
                .disabled(model.input == nil)
        }
        ViewCommands(model: model, viewport: viewport, threeD: threeD)
        // Replaces the text Find menu, which has nothing to search in this app.
        CommandGroup(replacing: .textEditing) {
            Button("Find…") { model.findFieldRequest += 1 }
                .keyboardShortcut("f")
                .disabled(model.input == nil)
            Button("Find Next") { model.findStep(by: 1) }
                .keyboardShortcut("g")
                .disabled(model.input == nil)
            Button("Find Previous") { model.findStep(by: -1) }
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .disabled(model.input == nil)
        }
        CommandGroup(after: .sidebar) {
            Button("2D View") { model.viewMode = .twoD }
                .keyboardShortcut("2", modifiers: .control)
            Button("3D View") { model.viewMode = .threeD }
                .keyboardShortcut("3", modifiers: .control)
            Divider()
        }
        CommandMenu("Checks") {
            Button("Previous Finding") { model.stepFinding(by: -1) }
                .keyboardShortcut(.upArrow)
            Button("Next Finding") { model.stepFinding(by: 1) }
                .keyboardShortcut(.downArrow)
            Divider()
            Button("Run Tests Again") { model.runAllTests() }
                .keyboardShortcut("k", modifiers: [.command, .shift])
            Button("Copy Findings as Text") { model.copyFindings() }
                .keyboardShortcut("c", modifiers: [.command, .shift])
        }
    }
}

extension ThreeDArea {
    /// The same zoom keys as the 2D canvas, for any keyboard layout:
    /// ⌘ + numpad plus, ⌘⇧1 and any ⌘ "+" zoom in; ⌘ + numpad minus zooms out.
    fileprivate func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        let controller = controller
        let box = windowBox
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Only for this view's own window or tab.
            guard event.window === box.window else { return event }
            if NSApp.keyWindow?.firstResponder is NSText { return event }
            let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
            // Arrow keys move the board, as in 2D; Shift moves further.
            if mods.subtracting(.shift).isEmpty, (123...126).contains(event.keyCode) {
                let step: CGFloat = mods.contains(.shift) ? 200 : 40
                var dx: CGFloat = 0, dy: CGFloat = 0
                switch event.keyCode {
                case 123: dx = -step
                case 124: dx = step
                case 125: dy = step
                default: dy = -step
                }
                // The view may be drawn mirrored (Flip X / Flip Y).
                if controller.mirrorX { dx = -dx }
                if controller.mirrorY { dy = -dy }
                controller.pan(dx: dx, dy: dy)
                return nil
            }
            guard mods.contains(.command), !mods.contains(.option), !mods.contains(.control) else { return event }
            let keypadPlus: UInt16 = 69, keypadMinus: UInt16 = 78, digitOne: UInt16 = 18
            if event.keyCode == keypadPlus || (event.keyCode == digitOne && mods.contains(.shift))
                || event.charactersIgnoringModifiers == "+" || event.characters == "+" {
                controller.zoom(by: 0.8)
                return nil
            }
            if event.keyCode == keypadMinus {
                controller.zoom(by: 1.25)
                return nil
            }
            return event
        }
    }
}

/// View menu items: zoom, rulers, selection and the layer tabs (⌘1, ⌘2, …).
struct ViewCommands: Commands {
    @ObservedObject var model: BoardModel
    let viewport: Viewport
    let threeD: ThreeDController

    var body: some Commands {
        CommandGroup(after: .toolbar) {
            // ⌘ + numpad plus and ⌘⇧1 also zoom in; the canvas key handler catches those.
            Button("Zoom In") {
                if model.viewMode == .threeD { threeD.zoom(by: 0.8) } else { viewport.zoomCentered(by: 1.25) }
            }
            .keyboardShortcut("+")
            Button("Zoom Out") {
                if model.viewMode == .threeD { threeD.zoom(by: 1.25) } else { viewport.zoomCentered(by: 0.8) }
            }
            .keyboardShortcut("-")
            Button("Zoom to Fit") {
                if model.viewMode == .threeD { threeD.fit() } else { model.fitRequest += 1 }
            }
            .keyboardShortcut("0")
            Divider()
            Button("Flip X (Mirror Left–Right)") { viewport.setFlip(x: !viewport.flipX) }
                .keyboardShortcut("x", modifiers: [.command, .shift])
            Button("Flip Y (Mirror Top–Bottom)") { viewport.setFlip(y: !viewport.flipY) }
                .keyboardShortcut("y", modifiers: [.command, .shift])
            Divider()
            Button(model.showRulers ? "Hide Rulers" : "Show Rulers") { model.showRulers.toggle() }
                .keyboardShortcut("r")
            Button("Switch Units (\(model.units.next.rawValue))") { model.units = model.units.next }
            Divider()
            Button("Clear All Guides") { model.clearGuides() }
                .disabled(model.guides.isEmpty)
            Button(model.showOrigin ? "Hide Origin" : "Show Origin") { model.showOrigin.toggle() }
                .keyboardShortcut("o", modifiers: [.command, .option])
            Button("Next Origin") { model.cycleOrigin() }
            Divider()
            Button("Clear Selection") { model.selection = nil; model.selectedFindingID = nil; model.findIndex = nil }
                .keyboardShortcut(.escape, modifiers: [])
        }
        CommandMenu("Layers") {
            ForEach(Array(model.tabs.prefix(9).enumerated()), id: \.offset) { index, tab in
                Button("Show \(model.title(of: tab))") { model.tab = tab }
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
            }
            Divider()
            // ⌥⌘ + tab number switches that tab's layer off (and on again).
            ForEach(Array(model.tabs.prefix(9).enumerated()), id: \.offset) { index, tab in
                if let name = tab.layerName {
                    Button("\(model.isActive(name) ? "Deactivate" : "Activate") \(model.title(of: tab))") {
                        model.toggleTabLayer(number: index + 1)
                    }
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: [.command, .option])
                }
            }
            Divider()
            Toggle("Show Components", isOn: $model.showComponents)
        }
    }
}

/// Makes the app behave like a normal app (Dock icon, key window) when started
/// from `swift run`, which launches a bare executable rather than an .app bundle.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        AppSettings.applyAppearance()
        // Started with `swift run` there is no app bundle, so give the Dock an icon. The
        // installed app uses its own icon, which macOS draws in the current style.
        if Bundle.main.bundleIdentifier == nil,
           let url = Bundle.module.url(forResource: "AppIcon", withExtension: "png"), let icon = NSImage(contentsOf: url) {
            NSApp.applicationIconImage = icon
        }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        BoardTabs.installTabKeys()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

struct ContentView: View {
    @EnvironmentObject var model: BoardModel
    var showWelcome = true

    var body: some View {
        HSplitView {
            LayerPanel()
                .frame(minWidth: 200, idealWidth: 230, maxWidth: 300)
            VStack(spacing: 0) {
                LayerTabBar()
                Divider()
                if let input = model.input {
                    if model.viewMode == .twoD {
                        BoardCanvasView(board: input.board)
                    } else {
                        ThreeDArea()
                    }
                } else if showWelcome {
                    EmptyStateView()
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(minWidth: 400)
            SidePanelView()
                .frame(minWidth: 260, idealWidth: 320, maxWidth: 460)
        }
        .navigationTitle(model.windowTitle)
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            guard let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url, url.pathExtension == "kicad_pcb" else { return }
                DispatchQueue.main.async { model.open(url) }
            }
            return true
        }
        .alert("Could not open board", isPresented: Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
    }
}

/// The 3D view, rebuilt when the board, its look, the layers or the options change.
struct ThreeDArea: View {
    @EnvironmentObject var model: BoardModel
    @EnvironmentObject var controller: ThreeDController
    @EnvironmentObject var viewport: Viewport
    @State private var keyMonitor: Any?
    @State private var windowBox = WindowBox()

    var body: some View {
        ZStack(alignment: .topLeading) {
            WindowReader(box: windowBox).frame(width: 0, height: 0)
            Board3DView(controller: controller)
                .scaleEffect(x: controller.mirrorX ? -1 : 1, y: controller.mirrorY ? -1 : 1)
            if model.showRulers {
                RulersView(origin: model.userOrigin)
                    .environmentObject(controller.rulerViewport)
            }
            VStack(alignment: .leading, spacing: 2) {
                if model.showRulers && !controller.rulersExact {
                    Text("Rulers are exact in the top view with the orthographic camera (eye button).")
                }
                if let s = controller.modelStatus { Text(s) }
                MissingModelsStatus()
            }
            .font(.system(size: 11))
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 6))
            .padding(model.showRulers ? BoardCanvasView.rulerSize + 6 : 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        }
        .onAppear {
            let m = model
            controller.onPickComponent = { m.selectComponent(reference: $0) }
            controller.load(model)
            controller.setMirror(x: viewport.flipX, y: viewport.flipY)
            installKeyMonitor()
        }
        .onDisappear {
            if let m = keyMonitor { NSEvent.removeMonitor(m) }
            keyMonitor = nil
        }
        .onChange(of: viewport.flipX) { _ in controller.setMirror(x: viewport.flipX, y: viewport.flipY) }
        .onChange(of: viewport.flipY) { _ in controller.setMirror(x: viewport.flipX, y: viewport.flipY) }
        .onChange(of: model.look) { _ in controller.load(model) }
        .onChange(of: model.showComponents) { _ in controller.load(model) }
        .onChange(of: model.url) { _ in controller.load(model) }
        .onChange(of: model.visibleLayers) { _ in controller.load(model) }
        .onChange(of: model.showZoneFills) { _ in controller.load(model) }
        .onChange(of: model.showVias) { _ in controller.load(model) }
        .onChange(of: model.showOrigin) { _ in controller.load(model) }
        .onChange(of: model.originCorner) { _ in controller.load(model) }
        .onChange(of: model.showShadow) { _ in controller.load(model) }
        .onChange(of: model.showReflection) { _ in controller.load(model) }
        .onChange(of: model.expandLayers) { _ in
            controller.load(model)
            controller.fit()
        }
        .onChange(of: model.dimensions) { _ in controller.load(model) }
        .onChange(of: model.units) { _ in controller.load(model) }
        .onChange(of: model.backgroundColor) { _ in controller.load(model) }
        .onChange(of: model.showBackground) { _ in controller.load(model) }
        .onChange(of: model.markMissingModels) { on in controller.setMarkMissing(on) }
    }
}

/// Shown in the view area while no board is open: the placeholder picture and an Open button.
struct EmptyStateView: View {
    @EnvironmentObject var model: BoardModel
    private static let picture: NSImage? = Bundle.module.url(forResource: "Placeholder", withExtension: "jpg").flatMap(NSImage.init(contentsOf:))

    var body: some View {
        // The picture sits in an overlay, so its fill size never grows the view and pushes
        // the card out of sight.
        Color.black
            .overlay {
                if let picture = Self.picture {
                    Image(nsImage: picture)
                        .resizable()
                        .scaledToFill()
                }
            }
            .clipped()
            .overlay {
                VStack(spacing: 10) {
                    Text("Open a KiCad board to review")
                        .font(.title3)
                        .foregroundStyle(.white)
                    Text("Choose a .kicad_pcb file, or drop one here. The .kicad_pro and .kicad_dru next to it are read too.")
                        .font(.callout)
                        .foregroundStyle(.white.opacity(0.75))
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 340)
                    Button("Open Board…") { model.showOpenPanel() }
                        .controlSize(.large)
                        .keyboardShortcut(.defaultAction)
                }
                .padding(20)
                .background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 12))
                .environment(\.colorScheme, .dark)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The "Mark missing 3D models" status: a green check when every model was found, red otherwise.
struct MissingModelsStatus: View {
    @EnvironmentObject var model: BoardModel

    var body: some View {
        if let s = model.missingModelsStatus {
            if model.missingModels?.all.isEmpty == true {
                Label(s, systemImage: "checkmark.circle.fill")
                    .foregroundStyle(Color(red: 0.2, green: 0.8, blue: 0.3))
            } else if model.missingModels != nil {
                // The same red error mark as in Findings.
                Label(s, systemImage: FindingSeverity.error.symbol)
                    .foregroundStyle(FindingSeverity.error.color)
            } else {
                Text(s)
            }
        }
    }
}

/// The boards opened lately, newest first, for File › Open Recent. Kept in the user
/// defaults, so the list survives a relaunch, and also passed to macOS for the Dock menu.
final class RecentBoards: ObservableObject {
    static let shared = RecentBoards()
    private static let key = "recentBoards"
    private static let limit = 10

    @Published private(set) var urls: [URL]

    private init() {
        let paths = UserDefaults.standard.stringArray(forKey: Self.key) ?? []
        urls = paths.map { URL(fileURLWithPath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    func add(_ url: URL) {
        let u = url.standardizedFileURL
        urls = Array(([u] + urls.filter { $0.standardizedFileURL != u }).prefix(Self.limit))
        save()
        NSDocumentController.shared.noteNewRecentDocumentURL(u)
    }

    /// The file name, plus its folder when two recent boards share a name.
    func title(for url: URL) -> String {
        let name = url.lastPathComponent
        guard urls.filter({ $0.lastPathComponent == name }).count > 1 else { return name }
        return "\(name) — \(url.deletingLastPathComponent().lastPathComponent)"
    }

    func remove(_ url: URL) {
        urls.removeAll { $0 == url }
        save()
    }

    func clear() {
        urls = []
        save()
        NSDocumentController.shared.clearRecentDocuments(nil)
    }

    private func save() {
        UserDefaults.standard.set(urls.map(\.path), forKey: Self.key)
    }
}
