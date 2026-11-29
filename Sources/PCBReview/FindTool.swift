import SwiftUI
import KiCadKit

/// One thing Find found: a part (by reference or value) or a net.
struct FindMatch: Equatable {
    var label: String
    var items: [BoardItem]
    var area: Rect
    /// The item to select, so the Inspector shows it.
    var select: BoardItem?
}

extension BoardModel {
    /// The items that flash red: the current Find match, else the selected finding's items.
    var flashItems: [BoardItem] {
        if let i = findIndex, findMatches.indices.contains(i) { return findMatches[i].items }
        return selectedFinding?.items ?? []
    }

    func clearFind() {
        findMatches = []
        findIndex = nil
        findQuery = nil
    }

    /// Searches part references first (exact, then partial), then nets, then part values.
    func matches(for query: String, in board: Board) -> [FindMatch] {
        var exactRefs: [FindMatch] = [], refs: [FindMatch] = [], values: [FindMatch] = []
        for (i, fp) in board.footprints.enumerated() {
            let pads = fp.pads.flatMap(\.outline)
            let area = fp.courtyardBounds ?? Rect.enclosing(pads) ?? Rect(minX: fp.position.x, minY: fp.position.y, maxX: fp.position.x, maxY: fp.position.y)
            let label = fp.value.isEmpty ? fp.reference : "\(fp.reference) · \(fp.value)"
            let m = FindMatch(label: label, items: [.footprint(i)], area: area, select: .footprint(i))
            if fp.reference.caseInsensitiveCompare(query) == .orderedSame {
                exactRefs.append(m)
            } else if fp.reference.localizedCaseInsensitiveContains(query) {
                refs.append(m)
            } else if fp.value.localizedCaseInsensitiveContains(query) {
                values.append(m)
            }
        }
        let byLabel = { (a: FindMatch, b: FindMatch) in a.label.localizedStandardCompare(b.label) == .orderedAscending }

        // Nets: flash every pad, track and via on the net.
        var netItems: [String: [BoardItem]] = [:], netPoints: [String: [Point]] = [:]
        func add(_ net: String?, _ item: BoardItem, _ points: [Point]) {
            guard let net, !net.isEmpty, net.localizedCaseInsensitiveContains(query) else { return }
            netItems[net, default: []].append(item)
            netPoints[net, default: []].append(contentsOf: points)
        }
        for (f, fp) in board.footprints.enumerated() {
            for (p, pad) in fp.pads.enumerated() { add(pad.net, .pad(footprint: f, pad: p), [pad.position]) }
        }
        for (i, t) in board.tracks.enumerated() { add(t.net, .track(i), t.centerline) }
        for (i, v) in board.vias.enumerated() { add(v.net, .via(i), [v.position]) }
        var exactNets: [FindMatch] = [], nets: [FindMatch] = []
        for (net, items) in netItems {
            guard let area = Rect.enclosing(netPoints[net] ?? []) else { continue }
            let pad = items.first { if case .pad = $0 { return true } else { return false } }
            let m = FindMatch(label: "Net \(net)", items: items, area: area, select: pad ?? items.first)
            if net.caseInsensitiveCompare(query) == .orderedSame || net.split(separator: "/").last.map({ $0.caseInsensitiveCompare(query) == .orderedSame }) == true {
                exactNets.append(m)
            } else {
                nets.append(m)
            }
        }
        return exactRefs + refs.sorted(by: byLabel) + exactNets.sorted(by: byLabel) + values.sorted(by: byLabel) + nets.sorted(by: byLabel)
    }

    /// Find (Return in the field), Find Next (⌘G, delta 1) and Find Previous (⇧⌘G, delta -1).
    func findStep(by delta: Int) {
        let q = findText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, let board = input?.board else {
            if q.isEmpty { findFieldRequest += 1 }
            return
        }
        if findQuery != q {
            findQuery = q
            findMatches = matches(for: q, in: board)
            findIndex = nil
        }
        guard !findMatches.isEmpty else { findIndex = nil; return }
        let next = findIndex.map { ($0 + delta + findMatches.count) % findMatches.count } ?? (delta >= 0 ? 0 : findMatches.count - 1)
        show(findMatches[next])
        findIndex = next
    }

    private func show(_ m: FindMatch) {
        selectedFindingID = nil
        for item in m.items {
            switch item {
            case .pad, .footprint: showComponents = true
            case .via: showVias = true
            case .zone: showZoneFills = true
            case .track: break
            }
        }
        if let s = m.select { selection = s }
        if case .footprint = m.select { sidePanel = .inspector }
        zoom(to: m.area)
    }
}

/// The Find field above the Measure button: type a reference (U302), a value or a net,
/// then Return. ⌘G and ⇧⌘G step through the matches.
struct FindField: View {
    @EnvironmentObject var model: BoardModel
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 16))
                    .foregroundStyle(.secondary)
                TextField("Find, e.g. U302", text: $model.findText)
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .onSubmit { model.findStep(by: 1) }
                    .onExitCommand { model.findText = ""; model.clearFind(); focused = false }
            }
            .help("Find a part by reference or value, or a net (⌘F). Return finds, ⌘G finds the next match, ⇧⌘G the previous one.")
            if let q = model.findQuery, q == model.findText.trimmingCharacters(in: .whitespacesAndNewlines) {
                HStack(spacing: 4) {
                    if model.findMatches.isEmpty {
                        Text("No match").foregroundStyle(.secondary)
                    } else {
                        Text(status).lineLimit(1).truncationMode(.tail)
                        Spacer(minLength: 4)
                        Button { model.findStep(by: -1) } label: { Image(systemName: "chevron.up") }
                            .help("Find Previous (⇧⌘G)")
                        Button { model.findStep(by: 1) } label: { Image(systemName: "chevron.down") }
                            .help("Find Next (⌘G)")
                    }
                }
                .font(.callout)
                .controlSize(.small)
                .buttonStyle(.borderless)
            }
        }
        .disabled(model.input == nil)
        .onChange(of: model.findFieldRequest) { _ in focused = true }
    }

    private var status: String {
        let n = model.findMatches.count
        guard let i = model.findIndex, model.findMatches.indices.contains(i) else { return n == 1 ? "1 match" : "\(n) matches" }
        return "\(i + 1) of \(n): \(model.findMatches[i].label)"
    }
}
