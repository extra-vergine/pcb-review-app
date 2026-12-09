import AppKit
import CoreText
import UniformTypeIdentifiers
import KiCadKit

/// A PDF report of every finding (whatever the list filter shows), grouped by check.
enum FindingsReport {
    @MainActor
    static func export(model: BoardModel) {
        guard model.report != nil else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        let base = model.url?.deletingPathExtension().lastPathComponent ?? "board"
        panel.nameFieldStringValue = "\(base) findings.pdf"
        panel.message = "Export the findings as a PDF report"
        panel.isExtensionHidden = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let text = content(model: model)
        let paper = NSPrintInfo.shared.paperSize
        if write(text, to: url, pageSize: paper.width > 100 ? paper : CGSize(width: 595, height: 842)) {
            model.lastReportExport = Date()
        } else {
            model.errorMessage = "Could not write \(url.lastPathComponent)."
        }
    }

    // MARK: Content

    @MainActor
    static func content(model: BoardModel) -> NSAttributedString {
        let out = NSMutableAttributedString()
        func para(_ spacingBefore: CGFloat, _ spacingAfter: CGFloat, indent: CGFloat = 0) -> NSParagraphStyle {
            let p = NSMutableParagraphStyle()
            p.paragraphSpacingBefore = spacingBefore
            p.paragraphSpacing = spacingAfter
            p.headIndent = indent
            p.firstLineHeadIndent = indent
            return p
        }
        func add(_ s: String, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor = .black,
                 style: NSParagraphStyle) {
            out.append(NSAttributedString(string: s + "\n", attributes: [
                .font: NSFont.systemFont(ofSize: size, weight: weight),
                .foregroundColor: color,
                .paragraphStyle: style,
            ]))
        }
        let gray = NSColor(white: 0.35, alpha: 1)
        let board = model.input?.board
        let name = model.url?.lastPathComponent ?? "Board"

        add("Design Review Findings", size: 20, weight: .bold, style: para(0, 4))
        add(name, size: 13, weight: .medium, style: para(0, 2))
        var info: [String] = []
        if let t = board?.title, !t.isEmpty { info.append(t) }
        if let r = board?.revision, !r.isEmpty { info.append("Rev. " + r) }
        if let c = board?.company, !c.isEmpty { info.append(c) }
        if !info.isEmpty { add(info.joined(separator: " · "), size: 10, color: gray, style: para(0, 2)) }
        let date = DateFormatter.localizedString(from: Date(), dateStyle: .long, timeStyle: .short)
        add("Report created " + date, size: 10, color: gray, style: para(0, 10))

        if let layers = board?.copperLayers, !layers.isEmpty {
            add("Copper layers", size: 14, weight: .semibold, style: para(6, 4))
            // Every type tag as wide as the widest, like in the app.
            let tagFont = NSFont.systemFont(ofSize: 10, weight: .semibold)
            let badgeWidth = ["signal", "power", "mixed", "jumper"]
                .map { (Layer.typeTitle($0) as NSString).size(withAttributes: [.font: tagFont]).width }
                .max() ?? 60
            let nameColumn: CGFloat = 8 + 150
            let columns = NSMutableParagraphStyle()
            columns.setParagraphStyle(para(2, 3, indent: 8))
            columns.tabStops = [NSTextTab(textAlignment: .left, location: nameColumn),
                                NSTextTab(textAlignment: .left, location: nameColumn + badgeWidth + 20)]
            for l in layers {
                // Name, then the type in its color (as in the app), then the zone nets, in columns.
                let line = NSMutableAttributedString(string: "• \(l.fullName)\t", attributes: [
                    .font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor.black,
                ])
                line.append(NSAttributedString(string: l.typeTitle, attributes: [
                    .font: NSFont.systemFont(ofSize: 10, weight: .semibold),
                    .foregroundColor: LayerTypeStyle.nsColor(l.type),
                    badgeKey: LayerTypeStyle.nsColor(l.type),
                    badgeWidthKey: NSNumber(value: Double(badgeWidth)),
                ]))
                let nets = board?.zoneNets(on: l.name) ?? []
                if !nets.isEmpty {
                    line.append(NSAttributedString(string: "\tzones: " + nets.joined(separator: ", "), attributes: [
                        .font: NSFont.systemFont(ofSize: 10), .foregroundColor: gray,
                    ]))
                }
                line.append(NSAttributedString(string: "\n"))
                line.addAttribute(.paragraphStyle, value: columns, range: NSRange(location: 0, length: line.length))
                out.append(line)
            }
        }

        let all = model.allFindings
        let count = { (s: FindingSeverity) in all.filter { $0.severity == s }.count }
        add("Summary", size: 14, weight: .semibold, style: para(6, 4))
        add("\(count(.error)) errors · \(count(.warning)) warnings · \(count(.info)) info · \(all.count) findings in all",
            size: 11, style: para(0, 2))
        if let r = model.report {
            add("Checks: " + (r.profile.map { "KiCad rules + \($0.name)" } ?? "KiCad rules only")
                + (model.drcFindings != nil ? ", with KiCad DRC as a cross-check" : ""), size: 10, color: gray, style: para(0, 2))
            for line in r.applied { add("• " + line, size: 9, color: gray, style: para(0, 1, indent: 8)) }
        }

        let units = model.units, o = model.userOrigin
        var suites: [CheckSuite] = [.kicad]
        if let p = model.report?.profile { suites.append(.fab(id: p.id, name: p.name)) }
        if model.drcFindings != nil { suites.append(.kicadDRC) }
        for suite in suites {
            let mine = all.filter { $0.suite == suite }
            if let badge = SourceBadge.image(FindingSource(suite), size: 12) {
                // The source badge in front of the suite title, as in the app.
                let title = NSMutableAttributedString(attributedString: imagePlaceholder(badge, descent: 3))
                title.append(NSAttributedString(string: "  " + suite.title + "\n", attributes: [
                    .font: NSFont.systemFont(ofSize: 15, weight: .bold), .foregroundColor: NSColor.black,
                ]))
                title.addAttribute(.paragraphStyle, value: para(16, 4), range: NSRange(location: 0, length: title.length))
                out.append(title)
            } else {
                add(suite.title, size: 15, weight: .bold, style: para(16, 4))
            }
            if mine.isEmpty {
                add("No findings", size: 10, color: gray, style: para(0, 2))
                continue
            }
            for kind in CheckKind.allCases {
                let list = mine.filter { $0.kind == kind }.sorted { $0.severity < $1.severity }
                guard !list.isEmpty else { continue }
                add("\(kind.title) (\(list.count))", size: 12, weight: .semibold, style: para(10, 3))
                for f in list {
                    let line = NSMutableAttributedString(string: f.severity.title.uppercased() + "  ", attributes: [
                        .font: NSFont.systemFont(ofSize: 8, weight: .bold),
                        .foregroundColor: NSColor(f.severity.color),
                    ])
                    line.append(NSAttributedString(string: f.message + "\n", attributes: [
                        .font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor.black,
                    ]))
                    line.addAttribute(.paragraphStyle, value: para(4, 1, indent: 8), range: NSRange(location: 0, length: line.length))
                    out.append(line)
                    var details: [String] = []
                    if let a = f.actual { details.append("Measured " + units.format(a)) }
                    if let r = f.required { details.append("Limit " + units.format(r)) }
                    if let l = f.layer { details.append(l) }
                    if f.kind != .ruleNotChecked {
                        details.append("X \(units.format(f.location.x - o.x, withUnit: false)) Y \(units.format(o.y - f.location.y, withUnit: false)) \(units.rawValue)")
                    }
                    details.append("Rule: " + f.rule.title)
                    add(details.joined(separator: " · "), size: 8.5, color: gray, style: para(0, 0, indent: 8))
                }
            }
        }
        return out
    }

    // MARK: Pages

    /// Text with this attribute (a color) gets a light gray tag behind it, with a thin
    /// border in that color, like the layer type labels in the app.
    static let badgeKey = NSAttributedString.Key("PCBReviewBadge")
    /// The width of the tag's text area, so all tags can be the same width.
    static let badgeWidthKey = NSAttributedString.Key("PCBReviewBadgeWidth")

    static func drawBadges(_ frame: CTFrame, in ctx: CGContext) {
        guard let lines = CTFrameGetLines(frame) as? [CTLine], !lines.isEmpty else { return }
        var origins = [CGPoint](repeating: .zero, count: lines.count)
        CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 0), &origins)
        let box = CTFrameGetPath(frame).boundingBox
        for (line, o) in zip(lines, origins) {
            guard let runs = CTLineGetGlyphRuns(line) as? [CTRun] else { continue }
            for run in runs {
                let attrs = CTRunGetAttributes(run) as NSDictionary
                guard let badge = attrs[badgeKey.rawValue] as? NSColor else { continue }
                let color = badge.cgColor
                var ascent: CGFloat = 0, descent: CGFloat = 0
                let w = CTRunGetTypographicBounds(run, CFRange(location: 0, length: 0), &ascent, &descent, nil)
                let x = CTLineGetOffsetForStringIndex(line, CTRunGetStringRange(run).location, nil)
                let width = max(CGFloat(w), CGFloat((attrs[badgeWidthKey.rawValue] as? NSNumber)?.doubleValue ?? 0))
                let rect = CGRect(x: box.minX + o.x + x - 4, y: box.minY + o.y - descent - 1.5,
                                  width: width + 8, height: ascent + descent + 3)
                let path = CGPath(roundedRect: rect, cornerWidth: 3, cornerHeight: 3, transform: nil)
                ctx.addPath(path)
                ctx.setFillColor(NSColor(white: 0.88, alpha: 1).cgColor)
                ctx.fillPath()
                ctx.addPath(path)
                ctx.setStrokeColor(color)
                ctx.setLineWidth(0.6)
                ctx.strokePath()
            }
        }
    }

    /// Marks a picture's place in the text. Core Text leaves its room empty (the run delegate
    /// gives the size) and `drawImages` draws the picture there.
    static let imageKey = NSAttributedString.Key("PCBReviewImage")

    static func imagePlaceholder(_ image: NSImage, descent: CGFloat) -> NSAttributedString {
        let metrics = UnsafeMutablePointer<CGFloat>.allocate(capacity: 3)
        metrics[0] = image.size.width
        metrics[1] = image.size.height - descent
        metrics[2] = descent
        var callbacks = CTRunDelegateCallbacks(
            version: kCTRunDelegateVersion1,
            dealloc: { $0.assumingMemoryBound(to: CGFloat.self).deallocate() },
            getAscent: { $0.assumingMemoryBound(to: CGFloat.self)[1] },
            getDescent: { $0.assumingMemoryBound(to: CGFloat.self)[2] },
            getWidth: { $0.assumingMemoryBound(to: CGFloat.self)[0] })
        guard let delegate = CTRunDelegateCreate(&callbacks, metrics) else {
            metrics.deallocate()
            return NSAttributedString(string: "")
        }
        return NSAttributedString(string: "\u{FFFC}", attributes: [
            NSAttributedString.Key(kCTRunDelegateAttributeName as String): delegate,
            imageKey: image,
            .foregroundColor: NSColor.clear,
        ])
    }

    static func drawImages(_ frame: CTFrame, in ctx: CGContext) {
        guard let lines = CTFrameGetLines(frame) as? [CTLine], !lines.isEmpty else { return }
        var origins = [CGPoint](repeating: .zero, count: lines.count)
        CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 0), &origins)
        let box = CTFrameGetPath(frame).boundingBox
        for (line, o) in zip(lines, origins) {
            guard let runs = CTLineGetGlyphRuns(line) as? [CTRun] else { continue }
            for run in runs {
                let attrs = CTRunGetAttributes(run) as NSDictionary
                guard let image = attrs[imageKey.rawValue] as? NSImage,
                      let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { continue }
                var ascent: CGFloat = 0, descent: CGFloat = 0
                let w = CTRunGetTypographicBounds(run, CFRange(location: 0, length: 0), &ascent, &descent, nil)
                let x = CTLineGetOffsetForStringIndex(line, CTRunGetStringRange(run).location, nil)
                ctx.draw(cg, in: CGRect(x: box.minX + o.x + x, y: box.minY + o.y - descent,
                                        width: CGFloat(w), height: ascent + descent))
            }
        }
    }

    /// Lays the text out on pages with margins and a page number footer.
    static func write(_ text: NSAttributedString, to url: URL, pageSize: CGSize) -> Bool {
        let margin: CGFloat = 50
        var box = CGRect(origin: .zero, size: pageSize)
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, [kCGPDFContextCreator: "PCB Review"] as CFDictionary) else { return false }
        let setter = CTFramesetterCreateWithAttributedString(text as CFAttributedString)
        let frameRect = CGRect(x: margin, y: margin + 16, width: pageSize.width - 2 * margin, height: pageSize.height - 2 * margin - 16)
        // First pass: where each page starts, so the footer can say "of N".
        var ranges: [CFRange] = []
        var start = 0
        while start < text.length {
            let frame = CTFramesetterCreateFrame(setter, CFRange(location: start, length: 0), CGPath(rect: frameRect, transform: nil), nil)
            let visible = CTFrameGetVisibleStringRange(frame)
            guard visible.length > 0 else { break }
            ranges.append(visible)
            start += visible.length
        }
        if ranges.isEmpty { ranges = [CFRange(location: 0, length: 0)] }
        for (i, range) in ranges.enumerated() {
            ctx.beginPDFPage(nil)
            let frame = CTFramesetterCreateFrame(setter, range, CGPath(rect: frameRect, transform: nil), nil)
            drawBadges(frame, in: ctx)
            CTFrameDraw(frame, ctx)
            drawImages(frame, in: ctx)
            let footer = NSAttributedString(string: "Page \(i + 1) of \(ranges.count)", attributes: [
                .font: NSFont.systemFont(ofSize: 8), .foregroundColor: NSColor(white: 0.45, alpha: 1),
            ])
            let line = CTLineCreateWithAttributedString(footer)
            let w = CTLineGetTypographicBounds(line, nil, nil, nil)
            ctx.textPosition = CGPoint(x: (pageSize.width - CGFloat(w)) / 2, y: margin - 10)
            CTLineDraw(line, ctx)
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return true
    }
}
