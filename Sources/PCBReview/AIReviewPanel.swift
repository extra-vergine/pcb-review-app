import AppKit
import Combine
import SwiftUI
import KiCadKit

// The AI review panel: a second opinion from Claude, shown in its own side panel tab.
// AI findings never go into the deterministic report, its counts, its PDF or its
// markers on the board; they only select and zoom to the parts and nets they name.

/// The state of one window's AI review.
struct AIReviewState {
    var result: AIReviewResult?
    var running = false
    var started: Date?
    var finished: Date?
    var thinking = ""
    var answerCharacters = 0
    var error: String?
    /// The model that answered, the time it took and the cost, after a run.
    var runInfo: String?
    var selectedID: Int?
    /// The board summary's size, for the estimate shown before a run.
    var briefTokens: Int?
}

extension AIModel {
    static var chosen: AIModel { AIModel.named(UserDefaults.standard.string(forKey: AppSettings.aiModel) ?? "") }

    /// A rough cost before a run: the summary in, and about 12,000 tokens of thinking and answer out.
    func estimate(inputTokens: Int) -> Double {
        (Double(inputTokens) * inputPrice + 12_000 * outputPrice) / 1_000_000
    }
}

enum AIStyle {
    static let tint = Color(red: 0.62, green: 0.42, blue: 0.95)

    static func color(_ level: AIFinding.Level) -> Color {
        switch level {
        case .high: return Color(red: 0.78, green: 0.35, blue: 0.95)
        case .medium: return Color(red: 0.52, green: 0.5, blue: 0.98)
        case .low: return .secondary
        }
    }

    static func dollars(_ v: Double) -> String {
        v < 0.01 ? "less than $0.01" : String(format: "$%.2f", v)
    }

    static func duration(_ s: TimeInterval) -> String {
        let t = Int(s.rounded())
        return t < 60 ? "\(t) s" : "\(t / 60) min \(t % 60) s"
    }
}

extension BoardModel {
    func resetAIReview() {
        aiTask?.cancel()
        aiTask = nil
        ai = AIReviewState()
    }

    /// The text sent to Claude for the open board.
    func aiBrief() -> String? {
        guard let input else { return nil }
        return AIReviewBrief.make(input: input, report: report, fileName: url?.lastPathComponent ?? "board.kicad_pcb")
    }

    func updateAIEstimate() {
        guard let brief = aiBrief() else { ai.briefTokens = nil; return }
        ai.briefTokens = AIModel.estimatedTokens(brief) + AIModel.estimatedTokens(AIReviewRequest.systemPrompt)
    }

    func runAIReview() {
        guard let brief = aiBrief() else { return }
        guard let key = APIKeyStore.read() else {
            ai.error = AIReviewError.noKey.errorDescription
            return
        }
        let model = AIModel.chosen
        let boardURL = url
        aiTask?.cancel()
        ai = AIReviewState(running: true, started: Date(), briefTokens: ai.briefTokens)
        aiTask = Task { [weak self] in
            do {
                let reader = try await AIReviewClient.run(brief: brief, model: model, key: key) { [weak self] r in
                    guard let self, self.url == boardURL, self.ai.running else { return }
                    self.ai.thinking = r.thinkingText
                    self.ai.answerCharacters = r.text.count
                }
                let result = try reader.result()
                guard let self, self.url == boardURL, !Task.isCancelled else { return }
                let answered = reader.model.flatMap { id in AIModel.all.first { $0.id == id } }
                let usedModel = answered ?? model
                var info = (answered?.name ?? reader.model ?? model.name)
                if reader.fellBack { info += " (the API moved the request to this model)" }
                let seconds = Date().timeIntervalSince(self.ai.started ?? Date())
                let u = reader.usage
                info += " · \(AIStyle.duration(seconds)) · \(u.inputTokens + u.cacheWriteTokens + u.cacheReadTokens) tokens in, \(u.outputTokens) out · about \(AIStyle.dollars(usedModel.cost(u)))"
                self.ai.result = result
                self.ai.runInfo = info
                self.ai.running = false
                self.ai.finished = Date()
            } catch {
                guard let self, self.url == boardURL else { return }
                self.ai.running = false
                if error is CancellationError || (error as? URLError)?.code == .cancelled {
                    self.ai.error = "Stopped."
                } else {
                    self.ai.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                }
            }
        }
    }

    func stopAIReview() {
        aiTask?.cancel()
        aiTask = nil
        ai.running = false
        ai.error = "Stopped."
    }

    /// Selects an AI finding: zooms to the parts it names, or else to the pads of the nets it names,
    /// and selects the first of them (a pad selection lights up its whole net).
    func focus(_ f: AIFinding) {
        ai.selectedID = f.id
        guard let board = input?.board else { return }
        var area: Rect?
        var first: BoardItem?
        func add(_ r: Rect) { area = area.map { $0.union(r) } ?? r }
        for ref in f.components {
            guard let i = board.footprints.firstIndex(where: { $0.reference.caseInsensitiveCompare(ref) == .orderedSame }) else { continue }
            let fp = board.footprints[i]
            first = first ?? .footprint(i)
            add(Self.rect(of: fp))
            showComponents = true
        }
        if area == nil {
            let nets = Set(f.nets)
            for (fi, fp) in board.footprints.enumerated() {
                for (pi, pad) in fp.pads.enumerated() where pad.net.map(nets.contains) == true {
                    first = first ?? .pad(footprint: fi, pad: pi)
                    let h = max(pad.size.width, pad.size.height) / 2
                    add(Rect(minX: pad.position.x - h, minY: pad.position.y - h, maxX: pad.position.x + h, maxY: pad.position.y + h))
                }
            }
            if first != nil { showComponents = true }
        }
        selectedFindingID = nil
        findIndex = nil
        selection = first
        if let area { zoom(to: area) }
    }

    private static func rect(of fp: Footprint) -> Rect {
        var r = Rect(minX: fp.position.x - 0.5, minY: fp.position.y - 0.5, maxX: fp.position.x + 0.5, maxY: fp.position.y + 0.5)
        for pad in fp.pads {
            let h = max(pad.size.width, pad.size.height) / 2
            r = r.union(Rect(minX: pad.position.x - h, minY: pad.position.y - h, maxX: pad.position.x + h, maxY: pad.position.y + h))
        }
        return r
    }

    func copyAIReview() {
        guard let r = ai.result else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(r.plainText(boardName: windowTitle, model: ai.runInfo ?? AIModel.chosen.name), forType: .string)
    }
}

struct AIReviewPanel: View {
    @EnvironmentObject var model: BoardModel
    @AppStorage(AppSettings.aiModel) private var modelID = AIModel.default.id
    @State private var hasKey = APIKeyStore.hasKey
    @State private var now = Date()
    private let clock = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
            Divider()
            content
        }
        .onAppear {
            hasKey = APIKeyStore.hasKey
            model.updateAIEstimate()
        }
        .onChange(of: model.report?.seconds) { _ in model.updateAIEstimate() }
        .onReceive(clock) { now = $0 }
        .onReceive(NotificationCenter.default.publisher(for: .aiKeyChanged)) { _ in hasKey = APIKeyStore.hasKey }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                Text("AI review")
                Spacer()
                if model.ai.running { ProgressView().controlSize(.small) }
            }
            .font(.system(size: NSFont.preferredFont(forTextStyle: .headline).pointSize * 1.5, weight: .bold))
            .foregroundStyle(AIStyle.tint)
            .padding(.top, 8)
            Text("A second opinion from Claude, separate from the deterministic checks. It can be wrong: check each point on the board before you act on it.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Picker("Model", selection: $modelID) {
                ForEach(AIModel.all) { Text($0.name).tag($0.id) }
            }
            .disabled(model.ai.running)
            if hasKey {
                HStack(spacing: 8) {
                    if model.ai.running {
                        Button { model.stopAIReview() } label: { Text("Stop").frame(maxWidth: .infinity) }
                    } else {
                        Button { model.runAIReview() } label: {
                            Text(model.ai.result == nil ? "Run AI Review" : "Run AI Review Again").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(AIStyle.tint)
                        .disabled(model.input == nil || model.report == nil)
                        .help("Sends a text summary of this board to Claude and lists what it finds")
                    }
                    Button { model.copyAIReview() } label: { Image(systemName: "doc.on.doc") }
                        .disabled(model.ai.result == nil)
                        .help("Copy the AI review as text")
                }
                if !model.ai.running, let tokens = model.ai.briefTokens {
                    let m = AIModel.named(modelID)
                    Text("Sends a text summary of the board (parts, pad nets, routing, rules; about \(tokens.formatted()) tokens) to Anthropic. Roughly \(AIStyle.dollars(m.estimate(inputTokens: tokens))) per run.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                APIKeyEntry()
            }
        }
    }

    @ViewBuilder private var content: some View {
        if model.ai.running {
            progress
        } else if let error = model.ai.error, model.ai.result == nil {
            message(error, symbol: error == "Stopped." ? "stop.circle" : "exclamationmark.triangle", color: error == "Stopped." ? .secondary : .orange)
        } else if let result = model.ai.result {
            results(result)
        } else {
            message(model.input == nil ? "Open a board first." : "Run the AI review to get Claude's findings for this board. It usually takes one to five minutes.",
                    symbol: "sparkles", color: .secondary)
        }
    }

    private func message(_ text: String, symbol: String, color: Color) -> some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.largeTitle).foregroundStyle(color)
            Text(text).multilineTextAlignment(.center).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var progress: some View {
        let elapsed = model.ai.started.map { AIStyle.duration(max(0, now.timeIntervalSince($0))) } ?? ""
        return VStack(alignment: .leading, spacing: 8) {
            Text(model.ai.answerCharacters > 0
                 ? "Writing findings… \(model.ai.answerCharacters.formatted()) characters · \(elapsed)"
                 : "Claude is reviewing the board… \(elapsed)")
                .font(.callout.monospacedDigit())
            if !model.ai.thinking.isEmpty {
                ScrollView {
                    Text(lastParagraphs(model.ai.thinking))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func lastParagraphs(_ s: String) -> String {
        let parts = s.components(separatedBy: "\n\n").filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return parts.suffix(3).joined(separator: "\n\n")
    }

    private func results(_ r: AIReviewResult) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            List {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Summary").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    Text(r.summary).font(.callout).textSelection(.enabled)
                }
                .padding(.vertical, 4)
                if r.findings.isEmpty {
                    Label("No findings", systemImage: "checkmark.circle").foregroundStyle(.secondary)
                }
                ForEach(r.findings) { f in AIFindingRow(finding: f) }
            }
            .listStyle(.plain)
            if let f = r.findings.first(where: { $0.id == model.ai.selectedID }) {
                Divider()
                AIFindingDetail(finding: f).padding(10)
            }
            if let info = model.ai.runInfo {
                Divider()
                Text(info + (model.ai.finished.map { " · " + FindingsPanel.when($0) } ?? ""))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct AIFindingRow: View {
    let finding: AIFinding
    @EnvironmentObject var model: BoardModel

    var body: some View {
        let selected = model.ai.selectedID == finding.id
        Button {
            model.focus(finding)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "sparkle")
                    .foregroundStyle(AIStyle.color(finding.severity))
                VStack(alignment: .leading, spacing: 1) {
                    Text(finding.title).font(.callout).lineLimit(3).multilineTextAlignment(.leading)
                    Text("\(finding.category) · \(finding.severity.title) severity")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
            }
            .padding(.vertical, 2)
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 5).fill(selected ? AIStyle.tint.opacity(0.22) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct AIFindingDetail: View {
    let finding: AIFinding

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Label("\(finding.severity.title) severity", systemImage: "sparkle")
                        .foregroundStyle(AIStyle.color(finding.severity))
                        .font(.headline)
                    Text("· \(finding.confidence.title) confidence").font(.callout).foregroundStyle(.secondary)
                }
                Text(finding.detail).font(.callout).textSelection(.enabled)
                if !finding.suggestion.isEmpty {
                    Text("Suggestion").font(.headline)
                    Text(finding.suggestion).font(.callout).textSelection(.enabled)
                }
                if !finding.components.isEmpty {
                    Text("Components: " + finding.components.joined(separator: ", ")).font(.caption).textSelection(.enabled)
                }
                if !finding.nets.isEmpty {
                    Text("Nets: " + finding.nets.joined(separator: ", ")).font(.caption).textSelection(.enabled)
                }
                Text("From Claude, not a rule check.").font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: 220)
    }
}

extension Notification.Name {
    static let aiKeyChanged = Notification.Name("aiKeyChanged")
}

/// Entering, replacing and removing the API key; used in the panel and in Settings.
struct APIKeyEntry: View {
    @State private var key = ""
    @State private var hasKey = APIKeyStore.hasKey
    @State private var status: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if hasKey {
                Label("An API key is saved in your Keychain.", systemImage: "key.fill")
                    .foregroundStyle(.secondary)
            } else {
                Text("The AI review needs an Anthropic API key. It is kept in your Mac's Keychain.")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                SecureField(hasKey ? "Paste a new key to replace it" : "Paste your API key (sk-ant-…)", text: $key)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(save)
                Button("Save", action: save).disabled(key.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            HStack {
                Link("Get a key at console.anthropic.com", destination: URL(string: "https://console.anthropic.com/settings/keys")!)
                    .font(.caption)
                Spacer()
                if hasKey {
                    Button("Remove Key") {
                        APIKeyStore.delete()
                        changed("The key was removed.")
                    }
                    .font(.caption)
                }
            }
            if let status { Text(status).font(.caption).foregroundStyle(.secondary) }
        }
    }

    private func save() {
        if let error = APIKeyStore.save(key) {
            status = error
        } else {
            key = ""
            changed("The key was saved.")
        }
    }

    private func changed(_ message: String) {
        hasKey = APIKeyStore.hasKey
        status = message
        NotificationCenter.default.post(name: .aiKeyChanged, object: nil)
    }
}
