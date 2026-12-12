import Foundation

// The AI review: a separately labeled second opinion from Claude. Nothing here
// feeds the deterministic checks; the app shows AI findings in their own panel.
// This file holds the parts that need no network or UI, so they are tested on
// Linux: the board summary sent to Claude, the request body, the streamed
// response reader and the result format.

// MARK: - Models

/// The Claude models the app offers, with their prices per million tokens (USD).
public struct AIModel: Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var note: String
    public var inputPrice: Double
    public var outputPrice: Double
    public var cacheReadPrice: Double

    public static let opus = AIModel(id: "claude-opus-5-5", name: "Claude Opus 5.5",
                                     note: "Most thorough; slower and costs more.",
                                     inputPrice: 4, outputPrice: 20, cacheReadPrice: 0.2)
    public static let sonnet = AIModel(id: "claude-sonnet-5-5", name: "Claude Sonnet 5.5",
                                       note: "Faster and about half the price.",
                                       inputPrice: 2, outputPrice: 10, cacheReadPrice: 0.1)
    public static let all = [opus, sonnet]
    public static let `default` = opus

    public static func named(_ id: String) -> AIModel { all.first { $0.id == id } ?? .default }

    /// Rough input size of a text: about 3.5 characters per token.
    public static func estimatedTokens(_ text: String) -> Int { Int((Double(text.utf8.count) / 3.5).rounded(.up)) }

    /// The cost of one run, from the token counts the API reported.
    public func cost(_ u: AIUsage) -> Double {
        (Double(u.inputTokens) * inputPrice
            + Double(u.cacheWriteTokens) * inputPrice * 1.25
            + Double(u.cacheReadTokens) * cacheReadPrice
            + Double(u.outputTokens) * outputPrice) / 1_000_000
    }
}

public struct AIUsage: Equatable, Sendable {
    public var inputTokens = 0
    public var cacheWriteTokens = 0
    public var cacheReadTokens = 0
    public var outputTokens = 0
    public init() {}
}

// MARK: - Result

/// What Claude sends back: a short overall summary and a list of findings.
public struct AIReviewResult: Codable, Equatable, Sendable {
    public var summary: String
    public var findings: [AIFinding]

    public init(summary: String, findings: [AIFinding]) {
        self.summary = summary
        self.findings = findings
    }
}

public struct AIFinding: Codable, Equatable, Identifiable, Sendable {
    /// Set by the app after decoding (the list position); not part of the model's answer.
    public var id: Int = 0
    public var severity: Level
    public var confidence: Level
    public var category: String
    public var title: String
    public var detail: String
    public var suggestion: String
    /// Footprint references, such as "U3" or "C12".
    public var components: [String]
    public var nets: [String]

    public enum Level: String, Codable, CaseIterable, Sendable {
        case high, medium, low
        public var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
        var rank: Int { [.high: 0, .medium: 1, .low: 2][self]! }
    }

    enum CodingKeys: String, CodingKey {
        case severity, confidence, category, title, detail, suggestion, components, nets
    }

    public init(severity: Level, confidence: Level, category: String, title: String, detail: String,
                suggestion: String, components: [String], nets: [String]) {
        self.severity = severity
        self.confidence = confidence
        self.category = category
        self.title = title
        self.detail = detail
        self.suggestion = suggestion
        self.components = components
        self.nets = nets
    }

    public static let categories = ["Power", "Decoupling", "Signal integrity", "Grounding", "Thermal", "EMC and ESD",
                                    "Placement", "Mechanical", "Manufacturing", "Assembly", "Silkscreen",
                                    "Testability", "Documentation", "Other"]
}

public extension AIReviewResult {
    /// Decodes the model's JSON answer, numbers the findings and sorts them by severity.
    static func decode(_ text: String) throws -> AIReviewResult {
        var r = try JSONDecoder().decode(AIReviewResult.self, from: Data(text.utf8))
        r.findings = r.findings.enumerated()
            .sorted { ($0.element.severity.rank, $0.offset) < ($1.element.severity.rank, $1.offset) }
            .map(\.element)
        for i in r.findings.indices { r.findings[i].id = i }
        return r
    }

    /// Plain text, for the clipboard.
    func plainText(boardName: String, model: String) -> String {
        var out = "AI review of \(boardName) by \(model). Suggestions, not rule checks: verify before acting.\n\n\(summary)\n"
        for f in findings {
            out += "\n[\(f.severity.title) severity, \(f.confidence.title.lowercased()) confidence] \(f.category): \(f.title)\n"
            out += f.detail + "\n"
            if !f.suggestion.isEmpty { out += "Suggestion: \(f.suggestion)\n" }
            if !f.components.isEmpty { out += "Components: \(f.components.joined(separator: ", "))\n" }
            if !f.nets.isEmpty { out += "Nets: \(f.nets.joined(separator: ", "))\n" }
        }
        return out
    }
}

// MARK: - Request

public enum AIReviewRequest {
    public static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!
    public static let apiVersion = "2026-10-21"
    /// Lets the API retry a declined request on another model by itself.
    public static let betas = "server-side-fallback-2026-07-01"

    public static let systemPrompt = """
    You are an experienced printed circuit board design reviewer. You review KiCad boards before \
    they are sent to a fab, the way a careful senior engineer would in a design review.

    You get a text summary of one board, made by the review app from the .kicad_pcb file (and the \
    .kicad_pro and .kicad_dru next to it when present): board outline and stackup, design rules and \
    net classes, every footprint with its position and the net of each pad, per-net routing \
    statistics, vias, zones and holes. There is no schematic: infer each part's function from its \
    reference, value, footprint and the nets it connects to, and say so when a conclusion rests on \
    such an inference. Coordinates are millimeters in KiCad board coordinates, X to the right and \
    Y down.

    The app has already run deterministic geometry checks (clearances, widths, drills, annular \
    rings, silkscreen, edge clearance) against the board's rules and a fab's capabilities, and it \
    shows those results to the user in a separate list. Their summary is at the end of the board \
    summary. Do not repeat them. Spend your effort on what rule checks cannot judge, for example:
    - Power: track widths and via counts for the current a net likely carries, regulator input and \
    output paths, reverse polarity and inrush protection, power entry.
    - Decoupling: whether each IC's supply pins have capacitors on the same net placed close to \
    them, bulk capacitance near regulators and connectors.
    - Grounding and return paths: ground pours and stitching, split planes, ground on each layer, \
    signals on layers with no nearby reference.
    - Signal integrity: crystals and oscillators close to their IC, differential pairs, USB and \
    other fast interfaces, long or unusually narrow signal routes.
    - Thermal: power parts without copper area or thermal vias.
    - EMC and ESD: protection on connector pins, filtering on cables leaving the board.
    - Placement, mechanical and assembly: connectors at the board edge, mounting holes, parts very \
    close to the edge or to each other, parts on both sides, polarity and pin-1 markings, fiducials.
    - Testability and documentation: test points on key nets, board title and revision text.

    Rules for your answer:
    - Report only what the summary supports. Do not invent parts, nets, values or measurements.
    - Name components by their exact reference (for example U3, C12) and nets by their exact net \
    name from the summary, in the components and nets fields, so the app can show them on the board.
    - Set confidence to low when a finding depends on guessing a part's function or on data the \
    summary does not have.
    - Severity high means likely to make the board fail or be unsafe; medium means likely to cause \
    trouble or rework; low means a good-practice improvement.
    - Prefer fewer, well-founded findings over many speculative ones. If the board looks good in an \
    area, say nothing about it.
    - Write in US English, plainly and briefly. The summary field is two to four sentences on the \
    overall state of the board.
    """

    /// The JSON schema of the answer (structured outputs).
    public static var schema: [String: Any] {
        let level: [String: Any] = ["type": "string", "enum": ["high", "medium", "low"]]
        let strings: [String: Any] = ["type": "array", "items": ["type": "string"]]
        let finding: [String: Any] = [
            "type": "object",
            "properties": [
                "severity": level,
                "confidence": level,
                "category": ["type": "string", "enum": AIFinding.categories],
                "title": ["type": "string"],
                "detail": ["type": "string"],
                "suggestion": ["type": "string"],
                "components": strings,
                "nets": strings,
            ],
            "required": ["severity", "confidence", "category", "title", "detail", "suggestion", "components", "nets"],
            "additionalProperties": false,
        ]
        return [
            "type": "object",
            "properties": [
                "summary": ["type": "string"],
                "findings": ["type": "array", "items": finding],
            ],
            "required": ["summary", "findings"],
            "additionalProperties": false,
        ]
    }

    /// The body of the Messages API request: streamed, with summarized thinking (shown as progress),
    /// structured output, and the board summary cached so a second run of the same board costs less.
    public static func body(brief: String, model: AIModel) throws -> Data {
        let json: [String: Any] = [
            "model": model.id,
            "max_tokens": 64000,
            "stream": true,
            "thinking": ["type": "adaptive", "display": "summarized"],
            "output_config": [
                "effort": "high",
                "format": ["type": "json_schema", "schema": schema],
            ],
            "fallbacks": "default",
            "system": systemPrompt,
            "messages": [[
                "role": "user",
                "content": [
                    ["type": "text", "text": brief, "cache_control": ["type": "ephemeral"]],
                    ["type": "text", "text": "Review this board and report your findings."],
                ],
            ]],
        ]
        return try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
    }

    /// The message of an API error body, or nil.
    public static func errorMessage(fromBody body: String) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any],
              let err = obj["error"] as? [String: Any] else { return nil }
        return err["message"] as? String
    }
}

// MARK: - Streamed response

/// Reads the server-sent events of a streamed Messages API response, one line at a time.
public struct AIStreamReader: Sendable {
    public private(set) var model: String?
    public private(set) var stopReason: String?
    public private(set) var refusalCategory: String?
    public private(set) var errorMessage: String?
    public private(set) var usage = AIUsage()
    /// True when the API moved the request to another model on its own.
    public private(set) var fellBack = false
    private var texts: [Int: String] = [:]
    private var thinking: [Int: String] = [:]

    public init() {}

    /// The answer text so far.
    public var text: String { texts.keys.sorted().map { texts[$0]! }.joined() }
    /// The summarized thinking so far, shown while Claude works.
    public var thinkingText: String { thinking.keys.sorted().map { thinking[$0]! }.joined(separator: "\n\n") }
    public var isFinished: Bool { stopReason != nil || errorMessage != nil }

    /// Feeds one line of the stream. Lines other than `data:` lines are ignored.
    public mutating func feed(line: String) {
        guard line.hasPrefix("data:") else { return }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        guard let obj = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any],
              let type = obj["type"] as? String else { return }
        switch type {
        case "message_start":
            let message = obj["message"] as? [String: Any]
            model = message?["model"] as? String ?? model
            if let u = message?["usage"] as? [String: Any] { read(usage: u) }
        case "content_block_start":
            guard let index = obj["index"] as? Int, let block = obj["content_block"] as? [String: Any] else { return }
            switch block["type"] as? String {
            case "text": texts[index] = block["text"] as? String ?? ""
            case "thinking": thinking[index] = block["thinking"] as? String ?? ""
            case "fallback":
                // Another model takes over; a partial answer before this point is not part of the result.
                fellBack = true
                texts = [:]
            default: break
            }
        case "content_block_delta":
            guard let index = obj["index"] as? Int, let delta = obj["delta"] as? [String: Any] else { return }
            switch delta["type"] as? String {
            case "text_delta": texts[index, default: ""] += delta["text"] as? String ?? ""
            case "thinking_delta": thinking[index, default: ""] += delta["thinking"] as? String ?? ""
            default: break
            }
        case "message_delta":
            if let d = obj["delta"] as? [String: Any] {
                if let s = d["stop_reason"] as? String { stopReason = s }
                if let details = d["stop_details"] as? [String: Any] { refusalCategory = details["category"] as? String }
            }
            if let u = obj["usage"] as? [String: Any] { read(usage: u) }
        case "error":
            let err = obj["error"] as? [String: Any]
            errorMessage = err?["message"] as? String ?? "The API reported an error."
        default:
            break
        }
    }

    private mutating func read(usage u: [String: Any]) {
        if let v = u["input_tokens"] as? Int { usage.inputTokens = v }
        if let v = u["cache_creation_input_tokens"] as? Int { usage.cacheWriteTokens = v }
        if let v = u["cache_read_input_tokens"] as? Int { usage.cacheReadTokens = v }
        if let v = u["output_tokens"] as? Int { usage.outputTokens = v }
    }

    /// The finished result, or an error that says in plain words what went wrong.
    public func result() throws -> AIReviewResult {
        if let errorMessage { throw AIReviewError.api(errorMessage) }
        switch stopReason {
        case "refusal":
            throw AIReviewError.declined(refusalCategory)
        case "max_tokens":
            throw AIReviewError.message("The answer was cut off because it got too long. Try again, or try the other model.")
        case nil:
            throw AIReviewError.message("The connection ended before the review was finished. Try again.")
        default:
            break
        }
        do {
            return try AIReviewResult.decode(text)
        } catch {
            throw AIReviewError.message("The answer could not be read (\(error.localizedDescription)). Try again.")
        }
    }
}

public enum AIReviewError: Error, LocalizedError, Equatable {
    case noKey
    case api(String)
    case declined(String?)
    case message(String)

    public var errorDescription: String? {
        switch self {
        case .noKey: return "Add your Anthropic API key in Settings › AI Review first."
        case .api(let m): return "The Claude API reported: \(m)"
        case .declined(let c):
            return "Claude declined to review this board" + (c.map { " (\($0))" } ?? "") + ". The deterministic checks are not affected."
        case .message(let m): return m
        }
    }
}

// MARK: - Board summary

/// The text summary of a board that is sent to Claude.
public enum AIReviewBrief {
    /// Beyond this many characters, per-pad net lists are left out to keep the request small.
    public static let padListLimit = 400_000

    public static func make(input: ReviewInput, report: CheckReport?, fileName: String) -> String {
        let full = build(input: input, report: report, fileName: fileName, padLists: true)
        if full.utf8.count <= padListLimit { return full }
        return build(input: input, report: report, fileName: fileName, padLists: false)
    }

    static func build(input: ReviewInput, report: CheckReport?, fileName: String, padLists: Bool) -> String {
        let b = input.board
        var o = ""
        func line(_ s: String = "") { o += s + "\n" }

        line("# Board: \(fileName)")
        var head: [String] = []
        if let t = b.title, !t.isEmpty { head.append("title \"\(t)\"") }
        if let r = b.revision, !r.isEmpty { head.append("revision \(r)") }
        if let d = b.date, !d.isEmpty { head.append("date \(d)") }
        if let c = b.company, !c.isEmpty { head.append("company \(c)") }
        head.append("file format \(b.version)")
        if let g = b.generatorVersion { head.append("KiCad \(g)") }
        line(head.joined(separator: ", "))
        for k in b.comments.keys.sorted() where !(b.comments[k] ?? "").isEmpty { line("Comment \(k): \(b.comments[k]!)") }
        if let r = b.outlineBounds {
            line("Outline: \(n(r.width)) x \(n(r.height)) mm, from (\(n(r.minX)), \(n(r.minY))) to (\(n(r.maxX)), \(n(r.maxY)))")
        } else {
            line("Outline: none found on Edge.Cuts")
        }
        let cutouts = b.outline.count
        line("Edge.Cuts shapes: \(cutouts)")
        line("Thickness: \(b.thickness.map { n($0) + " mm" } ?? "not set")" + (b.copperFinish.map { ", copper finish \($0)" } ?? ""))
        line("Copper layers (\(b.copperLayers.count)): " + b.copperLayers.map { l in
            var s = l.name
            if let u = l.userName, u != l.name { s += " \"\(u)\"" }
            if l.type != "signal" { s += " (\(l.type))" }
            return s
        }.joined(separator: ", "))
        if !b.stackup.isEmpty {
            line("Stackup: " + b.stackup.map { s in
                var parts = [s.name, s.type]
                if let t = s.thickness { parts.append(n(t) + " mm") }
                if let m = s.material { parts.append(m) }
                if let e = s.epsilonR { parts.append("er " + n(e)) }
                return parts.joined(separator: " ")
            }.joined(separator: "; "))
        }
        if let m = b.padToMaskClearance { line("Pad to mask clearance: \(n(m)) mm") }
        for w in input.warnings { line("Note: \(w)") }

        // Rules
        line()
        line("# Design rules")
        if let p = input.project {
            if !p.rules.isEmpty {
                line("Board setup: " + p.rules.keys.sorted().map { "\($0) \(n(p.rules[$0]!))" }.joined(separator: ", "))
            }
            for nc in p.netClasses.sorted(by: { $0.priority < $1.priority }) {
                var parts: [String] = []
                if let v = nc.clearance { parts.append("clearance \(n(v))") }
                if let v = nc.trackWidth { parts.append("track \(n(v))") }
                if let v = nc.viaDiameter { parts.append("via \(n(v))") }
                if let v = nc.viaDrill { parts.append("via drill \(n(v))") }
                if let v = nc.diffPairWidth { parts.append("diff pair width \(n(v))") }
                if let v = nc.diffPairGap { parts.append("diff pair gap \(n(v))") }
                line("Net class \(nc.name): " + parts.joined(separator: ", "))
            }
        } else {
            line("No .kicad_pro: net classes and board setup rules are unknown.")
        }
        if let r = input.customRules, !r.rules.isEmpty {
            for rule in r.rules {
                var s = "Custom rule \"\(rule.name)\""
                if let c = rule.condition { s += " when \(c)" }
                if let l = rule.layer { s += " on \(l)" }
                s += ": " + rule.constraints.map { c in
                    var parts = [c.type] + c.arguments
                    if let v = c.min { parts.append("min \(n(v))") }
                    if let v = c.opt { parts.append("opt \(n(v))") }
                    if let v = c.max { parts.append("max \(n(v))") }
                    return parts.joined(separator: " ")
                }.joined(separator: "; ")
                line(s)
            }
        }

        // Footprints
        line()
        line("# Footprints (\(b.footprints.count))")
        line(padLists
             ? "reference | value | footprint | side | x, y | rotation | attributes | pads (number=net)"
             : "reference | value | footprint | side | x, y | rotation | attributes | nets (pad lists left out: board too large)")
        for fp in b.footprints.sorted(by: { refOrder($0.reference, $1.reference) }) {
            var s = "\(fp.reference) | \(fp.value) | \(fp.libraryID) | \(fp.isBottom ? "bottom" : "top") | \(n(fp.position.x)), \(n(fp.position.y)) | \(n(fp.rotation))"
            s += " | " + (fp.attributes.isEmpty ? "-" : fp.attributes.joined(separator: " "))
            if padLists {
                s += " | " + fp.pads.map { p in
                    let net = p.net.map { $0.isEmpty ? "-" : $0 } ?? (p.kind == .npThruHole ? "NPTH" : "-")
                    return "\(p.number.isEmpty ? "?" : p.number)=\(net)"
                }.joined(separator: " ")
            } else {
                let nets = Set(fp.pads.compactMap(\.net).filter { !$0.isEmpty })
                s += " | \(fp.pads.count) pads: " + nets.sorted().joined(separator: " ")
            }
            line(s)
        }

        // Nets
        var stats: [String: NetStats] = [:]
        for p in b.pads { if let net = p.net, !net.isEmpty { stats[net, default: NetStats()].pads += 1 } }
        for t in b.tracks {
            guard let net = t.net, !net.isEmpty else { continue }
            var st = stats[net, default: NetStats()]
            let len: Double
            if case .arc(let mid) = t.kind { len = t.start.distance(to: mid) + mid.distance(to: t.end) } else { len = t.start.distance(to: t.end) }
            st.length[t.layer, default: 0] += len
            st.minWidth = min(st.minWidth, t.width)
            st.maxWidth = max(st.maxWidth, t.width)
            stats[net] = st
        }
        for v in b.vias { if let net = v.net, !net.isEmpty { stats[net, default: NetStats()].vias += 1 } }
        for z in b.zones where !z.isRuleArea {
            if let net = z.net, !net.isEmpty { stats[net, default: NetStats()].zoneLayers.formUnion(z.layers) }
        }
        line()
        line("# Nets (\(stats.count) used)")
        line("net | net class | pads | routed length per layer, mm | track width min-max | vias | zones on")
        for net in stats.keys.sorted() {
            let st = stats[net]!
            var s = net
            s += " | " + (input.project.map { $0.resolveNetClass(for: net).effective } ?? "-")
            s += " | \(st.pads)"
            s += " | " + (st.length.isEmpty ? "unrouted" : st.length.keys.sorted().map { "\($0) \(n(st.length[$0]!, 1))" }.joined(separator: ", "))
            s += " | " + (st.length.isEmpty ? "-" : st.minWidth == st.maxWidth ? n(st.minWidth) : "\(n(st.minWidth))-\(n(st.maxWidth))")
            s += " | \(st.vias)"
            s += " | " + (st.zoneLayers.isEmpty ? "-" : st.zoneLayers.sorted().joined(separator: ", "))
            line(s)
        }

        // Vias
        line()
        line("# Vias (\(b.vias.count))")
        let viaKinds = Dictionary(grouping: b.vias) { "\($0.kind.rawValue) \(n($0.size))/\(n($0.drill)) mm" }
        for k in viaKinds.keys.sorted() { line("\(k): \(viaKinds[k]!.count)") }

        // Zones
        line()
        line("# Zones (\(b.zones.count))")
        for z in b.zones {
            var s = z.isRuleArea ? "Rule area" : "Zone"
            if let name = z.name, !name.isEmpty { s += " \"\(name)\"" }
            if let net = z.net, !net.isEmpty { s += " net \(net)" }
            s += " on " + z.layers.joined(separator: ", ")
            if let r = Rect.enclosing(z.outline) { s += ", outline \(n(r.width)) x \(n(r.height)) mm at (\(n(r.minX)), \(n(r.minY)))" }
            if let k = z.keepout {
                let no = [("tracks", k.tracks), ("vias", k.vias), ("pads", k.pads), ("copper pour", k.copperPour), ("footprints", k.footprints)]
                    .filter(\.1).map(\.0)
                s += ", keeps out " + (no.isEmpty ? "nothing" : no.joined(separator: ", "))
            } else {
                s += z.filledPolygons.isEmpty ? ", not filled" : ", filled"
                if let c = z.clearance { s += ", clearance \(n(c))" }
                if let t = z.minThickness { s += ", min width \(n(t))" }
            }
            line(s)
        }

        // Holes
        let npth = b.pads.filter { $0.kind == .npThruHole }
        if !npth.isEmpty {
            line()
            line("# Non-plated holes (\(npth.count))")
            for p in npth {
                let d = p.drill.map { $0.isSlot ? "slot \(n($0.diameter)) x \(n($0.slotHeight!))" : "drill \(n($0.diameter))" } ?? "no drill"
                line("\(p.footprintReference): \(d) mm at (\(n(p.position.x)), \(n(p.position.y)))")
            }
        }

        // Board texts
        let texts = b.texts.filter { $0.footprintReference == nil && !$0.hidden && !$0.text.isEmpty }
        if !texts.isEmpty {
            line()
            line("# Board texts (\(texts.count))")
            for t in texts.prefix(200) {
                line("\(t.layer) at (\(n(t.position.x)), \(n(t.position.y))): \"\(t.text.replacingOccurrences(of: "\n", with: " / "))\"")
            }
        }

        // Deterministic results
        line()
        line("# Deterministic check results (already shown to the user; do not repeat)")
        if let report {
            line("Rules applied: " + (report.applied.isEmpty ? "-" : report.applied.joined(separator: "; ")))
            line("\(report.count(.error)) errors, \(report.count(.warning)) warnings, \(report.count(.info)) notes")
            let groups = Dictionary(grouping: report.findings) { "\($0.suite.title) / \($0.kind.title)" }
            for key in groups.keys.sorted() {
                let list = groups[key]!
                line("\(key): \(list.count)")
                for f in list.prefix(3) { line("  - \(f.message)") }
            }
        } else {
            line("Not available.")
        }
        return o
    }

    private struct NetStats {
        var pads = 0
        var length: [String: Double] = [:]
        var minWidth = Double.infinity
        var maxWidth = 0.0
        var vias = 0
        var zoneLayers: Set<String> = []
    }

    /// A number with up to `digits` decimals and no trailing zeros.
    static func n(_ v: Double, _ digits: Int = 3) -> String {
        guard v.isFinite else { return "?" }
        var s = String(format: "%.\(digits)f", v)
        if s.contains(".") {
            while s.hasSuffix("0") { s.removeLast() }
            if s.hasSuffix(".") { s.removeLast() }
        }
        return s == "-0" ? "0" : s
    }

    /// R2 before R10.
    static func refOrder(_ a: String, _ b: String) -> Bool {
        a.compare(b, options: [.numeric, .caseInsensitive]) == .orderedAscending
    }
}
