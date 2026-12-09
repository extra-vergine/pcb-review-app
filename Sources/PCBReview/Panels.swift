import AppKit
import SwiftUI
import KiCadKit

struct LayerPanel: View {
    @EnvironmentObject var model: BoardModel

    var body: some View {
        VStack(spacing: 8) {
            if let board = model.input?.board {
                BoardInfoHeader(board: board, fileName: model.url?.lastPathComponent)
                    .padding([.horizontal, .top], 8)
            }
            ScrollView {
                VStack(spacing: 8) { groups }
                    .padding(.horizontal, 8)
            }
            VStack(spacing: 6) {
                FindField()
                Button { model.toggleMeasuring() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "ruler").font(.system(size: 16))
                        Text(model.measuring ? "Measuring… (Esc to end)" : "Measure")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(model.measuring ? .accentColor : nil)
                .disabled(model.input == nil)
                .help("Measure between two points on the board: coordinates, distance and angle (M)")
                HStack(spacing: 6) {
                    Button { model.showOnly { $0.isCopper || $0.name == "Edge.Cuts" } } label: {
                        Text("Copper only").frame(maxWidth: .infinity)
                    }
                    Button { model.showOnly(\.visibleByDefault) } label: {
                        Text("Defaults").frame(maxWidth: .infinity)
                    }
                }
                FlipButtons()
                FrontBackButtons()
            }
            .controlSize(.large)
            .padding(.horizontal, 8)
            if model.viewMode == .threeD {
                ViewCubeView()
                    .frame(height: 150)
                    .padding(.horizontal, 8)
            }
            NavigatorView()
                .frame(height: 140)
                .padding(.horizontal, 8)
            Picker("", selection: $model.viewMode) {
                ForEach(ViewMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.large)
            .help("Switch between the 2D (⌃2) and 3D (⌃3) views")
            .padding([.horizontal, .bottom], 8)
        }
    }

    @ViewBuilder private var groups: some View {
        PanelGroup("Board") {
            Picker("Origin", selection: $model.originCorner) {
                Text("File origin (\(model.fileOriginPlace))").tag(OriginCorner?.none)
                ForEach(OriginCorner.allCases, id: \.self) { c in
                    Text(c.rawValue.capitalized).tag(OriginCorner?.some(c))
                }
            }
            Picker("Board", selection: $model.materialChoice) {
                Text("From file (\(model.fileMaterialName))").tag(BoardModel.fileChoice)
                Divider()
                ForEach(BoardAppearance.materialOptions) { Text($0.label).tag($0.id) }
            }
            Picker("Mask", selection: $model.maskChoice) {
                Text("From file (\(model.fileMaskName))").tag(BoardModel.fileChoice)
                Divider()
                ForEach(BoardAppearance.maskOptions) { Text($0.label).tag($0.id) }
            }
            Picker("Silkscreen", selection: $model.silkChoice) {
                Text("Automatic (to suit the mask)").tag(BoardModel.autoChoice)
                Text("From file (\(model.fileSilkName))").tag(BoardModel.fileChoice)
                Divider()
                ForEach(BoardAppearance.silkOptions) { Text($0.label).tag($0.id) }
            }
        }
        PanelGroup("Copper layers", hint: "⌥-click: all") {
            ForEach(model.layerList.filter(\.isCopper)) { row($0) }
        }
        PanelGroup("Other layers", hint: "⌥-click: all") {
            ForEach(model.layerList.filter { !$0.isCopper }) { row($0) }
        }
        PanelGroup("Other elements", hint: "⌥-click: all") {
            groupToggle("Components", \.showComponents, in: Self.elements)
                .help("Pads, footprint graphics and texts, and the 3D models")
            groupToggle("Vias", \.showVias, in: Self.elements)
            groupToggle("Zone fills", \.showZoneFills, in: Self.elements)
        }
        PanelGroup("Show / hide", hint: "⌥-click: all") {
            groupToggle("Rulers (⌘R)", \.showRulers, in: Self.showHide)
            groupToggle("Origin (⌥⌘O)", \.showOrigin, in: Self.showHide)
            groupToggle("Shadow (3D)", \.showShadow, in: Self.showHide)
                .help("A soft shadow under the board in the 3D view")
            groupToggle("Reflection (3D)", \.showReflection, in: Self.showHide)
                .help("A reflection of the board on the ground in the 3D view")
            groupToggle("Expand layers (3D)", \.expandLayers, in: Self.showHide)
                .help("Pulls the copper layers apart in 3D, with vias as barrels, to see how they run from layer to layer")
            groupToggle("Mark missing 3D models", \.markMissingModels, in: Self.showHide)
                .help("Red marks on parts whose board file names a 3D model that was not found or could not be converted")
            HStack(spacing: 8) {
                Toggle("Background", isOn: $model.showBackground)
                    .help("Off for no background (transparent), on screen and in the exports")
                Spacer()
                ColorSwatch(color: model.backgroundColor) { model.backgroundColor = $0 }
                    .contextMenu { Button("Reset Background") { model.resetBackground() } }
                    .opacity(model.showBackground ? 1 : 0.4)
            }
            .help("The background color of the 2D and 3D views")
        }
        PanelGroup("Dimensions", hint: "⌥-click: all") {
            groupToggle("Board, horizontal", \.showBoardWidth, in: Self.dimensions)
            groupToggle("Board, vertical", \.showBoardHeight, in: Self.dimensions)
            groupToggle("Mounting holes, horizontal", \.showHoleSpacingX, in: Self.dimensions)
            groupToggle("Mounting holes, vertical", \.showHoleSpacingY, in: Self.dimensions)
        }
    }

    static let elements: [ReferenceWritableKeyPath<BoardModel, Bool>] = [\.showComponents, \.showVias, \.showZoneFills]
    static let showHide: [ReferenceWritableKeyPath<BoardModel, Bool>] = [\.showRulers, \.showOrigin, \.showShadow, \.showReflection, \.expandLayers, \.markMissingModels]
    static let dimensions: [ReferenceWritableKeyPath<BoardModel, Bool>] =
        [\.showBoardWidth, \.showBoardHeight, \.showHoleSpacingX, \.showHoleSpacingY]

    /// A checkbox that switches the whole group when ⌥ is held.
    private func groupToggle(_ title: String, _ key: ReferenceWritableKeyPath<BoardModel, Bool>,
                             in group: [ReferenceWritableKeyPath<BoardModel, Bool>]) -> some View {
        let m = model
        return Toggle(title, isOn: Binding(
            get: { m[keyPath: key] },
            set: { value in
                if NSEvent.modifierFlags.contains(.option) {
                    for k in group where m[keyPath: k] != value { m[keyPath: k] = value }
                } else {
                    m[keyPath: key] = value
                }
            }))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// A layer row: a green check mark activates or deactivates the layer;
    /// clicking the color swatch opens the color picker for it.
    private func row(_ layer: LayerInfo) -> some View {
        let active = model.isActive(layer.name)
        return HStack(spacing: 10) {
            Button {
                if NSEvent.modifierFlags.contains(.option) {
                    model.setGroup(copper: layer.isCopper, active: !active)
                } else {
                    model.toggle(layer.name)
                }
            } label: {
                Image(systemName: active ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(active ? Color.green : Color.secondary)
                    .font(.system(size: 14))
            }
            .buttonStyle(.plain)
            .help((active ? "Deactivate \(layer.name)" : "Activate \(layer.name)") + ". ⌥-click for all \(layer.isCopper ? "copper" : "other") layers.")

            ColorSwatch(color: model.color(of: layer.name)) { model.setColor($0, for: layer.name) }
            .help("Choose a color for \(layer.name)")
            .contextMenu {
                Button("Reset Color") { model.resetColor(for: layer.name) }
            }

            Button {
                model.toggle(layer.name)
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(layer.displayName)
                            .lineLimit(1)
                            .foregroundStyle(active ? Color.primary : Color.secondary)
                        if !layer.zoneNets.isEmpty {
                            Text(layer.zoneNets.joined(separator: ", "))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .help("Nets filled by copper zones on this layer: " + layer.zoneNets.joined(separator: ", "))
                        }
                    }
                    Spacer(minLength: 0)
                    if let type = layer.copperType {
                        LayerTypeLabel(type: type, compact: true)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}

/// A titled group on a subtle rounded background, to separate the panel's areas.
struct PanelGroup<Content: View>: View {
    let title: String
    let hint: String?
    @ViewBuilder let content: Content

    init(_ title: String, hint: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.hint = hint
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                if let hint { Text(hint).font(.caption2).foregroundStyle(.tertiary) }
            }
            content
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.gray.opacity(0.16)))
    }
}

/// The most important facts about the board, at the top of the left panel.
struct BoardInfoHeader: View {
    let board: Board
    let fileName: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(board.title ?? fileName ?? "Board")
                .font(.headline).lineLimit(2)
                .help(fileName ?? "")
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 2) {
                info("Revision", board.revision ?? "–")
                info("Date", board.date ?? "–")
                info("Format", "KiCad \(board.generatorVersion ?? "?") (\(board.version))")
                info("Size", board.outlineBounds.map { String(format: "%.2f × %.2f mm", $0.width, $0.height) } ?? "–")
                info("Thickness", board.thickness.map { String(format: "%.2f mm", $0) } ?? "–")
                info("Copper layers", "\(board.copperLayers.count)")
            }
            .font(.caption)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.gray.opacity(0.16)))
    }

    private func info(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(value).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
        }
    }
}

/// Tabs above the canvas: all active layers, then each copper layer. ⌘1, ⌘2, … select them.
struct LayerTabBar: View {
    @EnvironmentObject var model: BoardModel

    var body: some View {
        HStack(spacing: 0) {
            if model.viewMode == .twoD {
                tabs
            } else {
                Text("3D view: drag to turn, scroll or pinch to zoom, two fingers or ⌥-drag to pan")
                    .font(.callout).foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                Spacer()
            }
        }
        .background(.bar)
    }

    private var tabs: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 2) {
                ForEach(Array(model.tabs.enumerated()), id: \.offset) { index, tab in
                    let selected = model.tab == tab
                    let inactive = tab.layerName.map { !model.isActive($0) } ?? false
                    Button {
                        model.tab = tab
                    } label: {
                        HStack(spacing: 6) {
                            if let name = tab.layerName {
                                RoundedRectangle(cornerRadius: 2).fill(model.color(of: name)).frame(width: 10, height: 10)
                            }
                            Text(model.title(of: tab))
                                .strikethrough(inactive)
                                .foregroundStyle(inactive ? Color.secondary : Color.primary)
                            if index < 9 {
                                Text("⌘\(index + 1)").foregroundStyle(.secondary).font(.caption)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(selected ? Color.accentColor.opacity(0.22) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(index < 9 && tab.layerName != nil
                          ? "⌘\(index + 1) shows this tab, ⌥⌘\(index + 1) switches its layer \(inactive ? "on" : "off")"
                          : model.title(of: tab))
                    .contextMenu {
                        if let name = tab.layerName {
                            Button(inactive ? "Activate Layer" : "Deactivate Layer") { model.toggle(name) }
                        }
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
        }
    }
}

/// Flip X / Flip Y toggles. A separate view so only it redraws when the viewport changes.
struct FlipButtons: View {
    @EnvironmentObject var viewport: Viewport

    var body: some View {
        HStack(spacing: 6) {
            Toggle(isOn: Binding(get: { viewport.flipX }, set: { viewport.setFlip(x: $0) })) {
                Label("Flip X", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                    .frame(maxWidth: .infinity)
            }
            .help("Mirror left–right (⇧⌘X)")
            Toggle(isOn: Binding(get: { viewport.flipY }, set: { viewport.setFlip(y: $0) })) {
                Label("Flip Y", systemImage: "arrow.up.and.down.righttriangle.up.righttriangle.down")
                    .frame(maxWidth: .infinity)
            }
            .help("Mirror top–bottom (⇧⌘Y)")
        }
        .toggleStyle(.button)
        .labelStyle(.titleAndIcon)
    }
}

/// Front: the board seen from the top side. Back: seen from the bottom side, mirrored
/// as in KiCad's bottom view (2D), or with the camera underneath the board (3D).
struct FrontBackButtons: View {
    @EnvironmentObject var model: BoardModel
    @EnvironmentObject var viewport: Viewport
    @EnvironmentObject var threeD: ThreeDController

    var body: some View {
        HStack(spacing: 6) {
            Button { show(back: false) } label: {
                Label("Front", systemImage: "square.3.layers.3d.top.filled").frame(maxWidth: .infinity)
            }
            .help("View the board from the top side")
            Button { show(back: true) } label: {
                Label("Back", systemImage: "square.3.layers.3d.bottom.filled").frame(maxWidth: .infinity)
            }
            .help("View the board from the bottom side")
        }
        .labelStyle(.titleAndIcon)
    }

    private func show(back: Bool) {
        if model.viewMode == .threeD {
            // The camera underneath already shows the bottom mirrored, so no flips.
            viewport.setFlip(x: false, y: false)
            threeD.look(from: SIMD3(0, back ? -1 : 1, 0))
        } else {
            viewport.setFlip(x: back, y: false)
        }
    }
}

struct InspectorPanel: View {
    @EnvironmentObject var model: BoardModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let input = model.input {
                    if let item = model.selection {
                        SelectionDetails(item: item, input: input)
                    } else {
                        BoardSummary(input: input)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
        }
    }
}

/// A titled group of label/value rows.
struct InfoSection: View {
    let title: String
    let rows: [(String, String)]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline)
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(alignment: .firstTextBaseline) {
                    Text(row.0).foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Text(row.1).multilineTextAlignment(.trailing).textSelection(.enabled)
                }
                .font(.callout)
            }
        }
    }
}

func mm(_ v: Double?) -> String {
    guard let v else { return "–" }
    return String(format: "%.3f mm", v)
}

struct BoardSummary: View {
    let input: ReviewInput

    var body: some View {
        let b = input.board
        VStack(alignment: .leading, spacing: 14) {
            InfoSection(title: b.title ?? "Board", rows: [
                ("Revision", b.revision ?? "–"),
                ("Date", b.date ?? "–"),
                ("Format", "\(b.version) (KiCad \(b.generatorVersion ?? "?"))"),
                ("Size", b.outlineBounds.map { String(format: "%.2f × %.2f mm", $0.width, $0.height) } ?? "–"),
                ("Thickness", mm(b.thickness)),
                ("Copper layers", "\(b.copperLayers.count)"),
            ])
            CopperLayersSection(board: b)
            InfoSection(title: "Contents", rows: [
                ("Footprints", "\(b.footprints.count)"),
                ("Pads", "\(b.pads.count)"),
                ("Tracks", "\(b.tracks.count)"),
                ("Vias", "\(b.vias.count)"),
                ("Zones", "\(b.zones.filter { !$0.isRuleArea }.count)"),
                ("Rule areas", "\(b.zones.filter(\.isRuleArea).count)"),
                ("Nets", "\(b.nets.count)"),
            ])
            if let p = input.project {
                InfoSection(title: "Net classes", rows: p.netClasses.sorted { $0.priority < $1.priority }.map { nc -> (String, String) in
                    let count = b.nets.filter { p.resolveNetClass(for: $0).effective == nc.name }.count
                    return (nc.name, "\(count) nets · \(String(format: "%.2f", nc.clearance ?? 0)) mm clr")
                })
            }
            if let r = input.customRules, !r.rules.isEmpty {
                InfoSection(title: "Custom rules", rows: r.rules.map { rule in
                    (rule.name, rule.constraints.map(\.type).joined(separator: ", "))
                })
            }
            if !input.warnings.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Warnings").font(.headline)
                    ForEach(input.warnings, id: \.self) { Text($0).font(.callout).foregroundStyle(.orange) }
                }
            }
            Text("Click an item on the board to inspect it.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}

struct SelectionDetails: View {
    let item: BoardItem
    let input: ReviewInput

    var body: some View {
        let b = input.board
        VStack(alignment: .leading, spacing: 14) {
            switch item {
            case .pad(let f, let p):
                let fp = b.footprints[f], pad = fp.pads[p]
                InfoSection(title: "Pad \(fp.reference).\(pad.number)", rows: [
                    ("Type", "\(pad.kind.rawValue), \(pad.shape.rawValue)"),
                    ("Size", String(format: "%.3f × %.3f mm", pad.size.width, pad.size.height)),
                    ("Drill", pad.drill.map { d in d.slotHeight.map { String(format: "%.3f × %.3f mm slot", d.diameter, $0) } ?? mm(d.diameter) } ?? "–"),
                    ("Position", position(pad.position)),
                    ("Rotation", String(format: "%.1f°", pad.rotation)),
                    ("Layers", pad.copperLayers.joined(separator: ", ")),
                ])
                netSection(pad.net)
                footprintSection(fp)
            case .footprint(let f):
                footprintSection(b.footprints[f])
            case .track(let i):
                let t = b.tracks[i]
                InfoSection(title: t.isArc ? "Track arc" : "Track", rows: [
                    ("Width", mm(t.width)),
                    ("Layer", t.layer),
                    ("Length", mm(length(t.centerline))),
                    ("Start", position(t.start)),
                    ("End", position(t.end)),
                ])
                netSection(t.net)
            case .via(let i):
                let v = b.vias[i]
                InfoSection(title: "Via", rows: [
                    ("Type", v.kind.rawValue),
                    ("Diameter", mm(v.size)),
                    ("Drill", mm(v.drill)),
                    ("Annular ring", mm(v.annularRing)),
                    ("Layers", "\(v.endLayers.joined(separator: " → ")) (\(v.spannedLayers.count))"),
                    ("Position", position(v.position)),
                ])
                netSection(v.net)
            case .zone(let i):
                let z = b.zones[i]
                InfoSection(title: "Zone \(z.name ?? "")", rows: [
                    ("Layers", z.layers.joined(separator: ", ")),
                    ("Min width", mm(z.minThickness)),
                    ("Pad clearance", mm(z.clearance)),
                    ("Fill islands", "\(z.filledPolygons.count)"),
                ])
                netSection(z.net)
            }
        }
    }

    @ViewBuilder
    private func netSection(_ net: String?) -> some View {
        if let net {
            let b = input.board
            let tracks = b.tracks.filter { $0.net == net }
            let resolution = input.project?.resolveNetClass(for: net)
            let nc = resolution.flatMap { input.project?.netClass(named: $0.effective) }
            InfoSection(title: "Net", rows: [
                ("Name", net),
                ("Net class", resolution.map { $0.matched.isEmpty ? "\($0.effective) (no pattern matched)" : $0.effective } ?? "–"),
                ("Class clearance", mm(nc?.clearance)),
                ("Class track width", mm(nc?.trackWidth)),
                ("Pads", "\(b.pads.filter { $0.net == net }.count)"),
                ("Tracks", "\(tracks.count), \(String(format: "%.1f", tracks.reduce(0) { $0 + length($1.centerline) })) mm"),
                ("Vias", "\(b.vias.filter { $0.net == net }.count)"),
                ("Track widths", Set(tracks.map(\.width)).sorted().map { String(format: "%.2f", $0) }.joined(separator: ", ")),
            ])
        } else {
            InfoSection(title: "Net", rows: [("Name", "none")])
        }
    }

    private func footprintSection(_ fp: Footprint) -> some View {
        ComponentSection(footprint: fp)
    }

    private func position(_ p: Point) -> String { String(format: "%.3f, %.3f", p.x, p.y) }

    private func length(_ pts: [Point]) -> Double {
        zip(pts, pts.dropFirst()).reduce(0) { $0 + $1.0.distance(to: $1.1) }
    }
}

/// Everything about a component: its fields from the schematic, placement, and a datasheet button.
struct ComponentSection: View {
    let footprint: Footprint
    @State private var status: String?
    @State private var downloading = false

    private static let shown: Set<String> = ["Reference", "Value", "Footprint", "Datasheet", "Description"]

    var body: some View {
        let fp = footprint
        let p = fp.properties
        let description = p["Description"].flatMap { $0.isEmpty ? nil : $0 }
        let extras = p.filter { !Self.shown.contains($0.key) && !$0.value.isEmpty && !$0.key.hasPrefix("ki_") }
            .sorted { $0.key.localizedCaseInsensitiveCompare($1.key) == .orderedAscending }
        var rows: [(String, String)] = [
                ("Value", fp.value),
                ("Description", description ?? "–"),
                ("Footprint", fp.libraryID),
                ("Side", fp.isBottom ? "Bottom" : "Top"),
                ("Position", String(format: "%.3f, %.3f", fp.position.x, fp.position.y)),
                ("Rotation", String(format: "%.1f°", fp.rotation)),
                ("Pads", "\(fp.pads.count)"),
                ("Type", fp.attributes.isEmpty ? "–" : fp.attributes.joined(separator: ", ")),
                ("Sheet", fp.sheetName ?? "–"),
                ("3D model", fp.models.first.map { ($0.path as NSString).lastPathComponent } ?? "–"),
        ]
        rows += extras.map { ($0.key, $0.value) }
        return VStack(alignment: .leading, spacing: 10) {
            InfoSection(title: "Component \(fp.reference)", rows: rows)
            if let link = datasheet {
                HStack {
                    Button {
                        download(link)
                    } label: {
                        Label(downloading ? "Downloading…" : "Download Datasheet", systemImage: "arrow.down.doc")
                    }
                    .disabled(downloading)
                    Button("Open") { open(link) }
                        .help(link)
                }
                if let status { Text(status).font(.caption).foregroundStyle(.secondary) }
            } else {
                Text("No datasheet link in this component's Datasheet field.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .onChange(of: footprint.reference) { _ in status = nil }
    }

    /// The Datasheet field, if it holds a link or a file path.
    private var datasheet: String? {
        guard let d = footprint.properties["Datasheet"]?.trimmingCharacters(in: .whitespaces),
              !d.isEmpty, d != "~" else { return nil }
        return d
    }

    private func url(_ link: String) -> URL? {
        if link.hasPrefix("http://") || link.hasPrefix("https://") { return URL(string: link) }
        if link.hasPrefix("www.") { return URL(string: "https://" + link) }
        if link.hasPrefix("/") || link.hasPrefix("~") { return URL(fileURLWithPath: (link as NSString).expandingTildeInPath) }
        return URL(string: link)
    }

    private func open(_ link: String) {
        guard let u = url(link) else { status = "This is not a link: \(link)"; return }
        NSWorkspace.shared.open(u)
    }

    /// Downloads the datasheet into the Downloads folder and shows it in the Finder.
    /// If the site does not hand out a PDF, the page opens in the browser instead.
    private func download(_ link: String) {
        guard let u = url(link) else { status = "This is not a link: \(link)"; return }
        if u.isFileURL { NSWorkspace.shared.activateFileViewerSelecting([u]); return }
        downloading = true
        status = nil
        let reference = footprint.reference
        Task { @MainActor in
            defer { downloading = false }
            do {
                var request = URLRequest(url: u)
                request.setValue("Mozilla/5.0 (Macintosh) PCBReview", forHTTPHeaderField: "User-Agent")
                let (temp, response) = try await URLSession.shared.download(for: request)
                let mime = response.mimeType ?? ""
                guard mime.contains("pdf") || u.pathExtension.lowercased() == "pdf" else {
                    try? FileManager.default.removeItem(at: temp)
                    NSWorkspace.shared.open(u)
                    status = "The link leads to a web page, so it opened in your browser."
                    return
                }
                let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
                var name = response.suggestedFilename ?? u.lastPathComponent
                if name.isEmpty || name == "/" { name = "\(reference) datasheet.pdf" }
                if !name.lowercased().hasSuffix(".pdf") { name += ".pdf" }
                var target = downloads.appendingPathComponent(name)
                var n = 2
                while FileManager.default.fileExists(atPath: target.path) {
                    target = downloads.appendingPathComponent((name as NSString).deletingPathExtension + " \(n).pdf")
                    n += 1
                }
                try FileManager.default.moveItem(at: temp, to: target)
                NSWorkspace.shared.activateFileViewerSelecting([target])
                status = "Saved to Downloads as \(target.lastPathComponent)."
            } catch {
                status = "Download failed: \(error.localizedDescription)"
            }
        }
    }
}

/// The look of each copper layer type, the same in the layer list, the Inspector and
/// the PDF report: one symbol and one color per type. Red stays for errors.
enum LayerTypeStyle {
    static func symbol(_ type: String) -> String {
        switch type {
        case "power": return "bolt.fill"
        case "signal": return "waveform.path"
        case "mixed": return "circle.lefthalf.filled"
        case "jumper": return "link"
        default: return "square.stack.3d.up"
        }
    }

    /// Red, green and blue from 0 to 1.
    static func rgb(_ type: String) -> (Double, Double, Double) {
        switch type {
        case "power": return (0.93, 0.55, 0.0)   // orange
        case "signal": return (0.16, 0.70, 0.42) // light green
        case "mixed": return (0.58, 0.35, 0.85)  // purple
        default: return (0.5, 0.5, 0.5)          // gray
        }
    }

    static func color(_ type: String) -> Color {
        let c = rgb(type)
        return Color(red: c.0, green: c.1, blue: c.2)
    }

    static func nsColor(_ type: String) -> NSColor {
        let c = rgb(type)
        return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1)
    }

    static func title(_ type: String) -> String {
        Layer.typeTitle(type)
    }
}

/// The colored symbol and name of a copper layer type, e.g. a bolt and "Power plane".
struct LayerTypeLabel: View {
    let type: String
    var compact = false

    private var font: NSFont { NSFont.preferredFont(forTextStyle: compact ? .caption1 : .callout) }

    private static func text(_ type: String, compact: Bool) -> String {
        compact && type == "power" ? "Power" : LayerTypeStyle.title(type)
    }

    /// All tags of one size get the width of the widest, so they line up.
    private var tagWidth: CGFloat {
        let f = font
        let widest = ["signal", "power", "mixed", "jumper"]
            .map { (Self.text($0, compact: compact) as NSString).size(withAttributes: [.font: f]).width }
            .max() ?? 40
        return ceil(widest + f.pointSize * 1.25 + 4)
    }

    var body: some View {
        HStack(spacing: 3) {
            if type == "signal" {
                // SF Symbols has no plain sine wave, so it is drawn.
                SineWave()
                    .stroke(style: StrokeStyle(lineWidth: max(1.2, font.pointSize / 9), lineCap: .round, lineJoin: .round))
                    .frame(width: font.pointSize * 1.15, height: font.pointSize * 0.7)
            } else {
                Image(systemName: LayerTypeStyle.symbol(type))
                    .frame(width: font.pointSize * 1.15)
            }
            Text(Self.text(type, compact: compact))
        }
        .font(compact ? .caption : .callout)
        .foregroundStyle(LayerTypeStyle.color(type))
        .lineLimit(1)
        .fixedSize()
        .frame(width: tagWidth)
        .padding(.horizontal, 5)
        .padding(.vertical, 1.5)
        // A light gray tag, in the gray of the group titles, with a thin border in the type's color.
        .background(RoundedRectangle(cornerRadius: 4).fill(Color.secondary.opacity(0.22)))
        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(LayerTypeStyle.color(type), lineWidth: 0.75))
        .help("Layer type in KiCad's Board Setup: \(LayerTypeStyle.title(type))")
    }
}

/// One period of a sine wave across the frame.
struct SineWave: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let steps = 32
        for i in 0...steps {
            let t = Double(i) / Double(steps)
            let pt = CGPoint(x: rect.minX + rect.width * t, y: rect.midY - rect.height / 2 * sin(t * 2 * .pi))
            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        return p
    }
}

/// Each copper layer with its type and the nets its copper zones fill.
struct CopperLayersSection: View {
    let board: Board

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Copper layers").font(.headline)
            ForEach(board.copperLayers, id: \.name) { l in
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(l.fullName).foregroundStyle(.secondary)
                        let nets = board.zoneNets(on: l.name)
                        if !nets.isEmpty {
                            Text("Zones: " + nets.joined(separator: ", "))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                    Spacer(minLength: 8)
                    LayerTypeLabel(type: l.type)
                }
                .font(.callout)
            }
        }
    }
}
