import AppKit
import SwiftUI
import KiCadKit

/// The measure tool: click a start point and an end point on the 2D board. Points snap to
/// pad and via centers within a few pixels.
struct Measurement: Equatable {
    var start: Point
    var end: Point?
}

extension BoardModel {
    /// Turns the measure tool on or off; on switches to the 2D view.
    func toggleMeasuring() {
        measuring.toggle()
        measurement = nil
        if measuring, viewMode != .twoD { viewMode = .twoD }
    }

    /// A click while measuring: the first sets the start, the second the end, the next starts over.
    func measureClick(at p: Point) {
        if let m = measurement, m.end == nil {
            measurement?.end = p
        } else {
            measurement = Measurement(start: p, end: nil)
        }
    }

    /// The nearest pad or via center within `radius` mm of `p`, else `p` itself.
    func snapped(_ p: Point, radius: Double) -> Point {
        guard let board = input?.board else { return p }
        var best = p, bestDistance = radius
        func consider(_ q: Point) {
            let d = hypot(q.x - p.x, q.y - p.y)
            if d < bestDistance { best = q; bestDistance = d }
        }
        for fp in board.footprints { for pad in fp.pads { consider(pad.position) } }
        for via in board.vias { consider(via.position) }
        return best
    }
}

/// Lengths and angles for a measurement, relative to the user origin with Y pointing up.
struct MeasureNumbers {
    let start: Point, end: Point
    let dx: Double, dy: Double, distance: Double
    /// Degrees from +X, counterclockwise, -180…180.
    let angle: Double

    init(start: Point, end: Point) {
        self.start = start
        self.end = end
        dx = end.x - start.x
        dy = start.y - end.y
        distance = hypot(dx, dy)
        angle = atan2(dy, dx) * 180 / .pi
    }
}

enum MeasureRenderer {
    static let color = Color(red: 1, green: 0.85, blue: 0.1)

    static func draw(start: Point, end: Point, in ctx: GraphicsContext, transform t: ViewTransform, label: String) {
        let a = t.screen(start), b = t.screen(end)
        var line = Path()
        line.move(to: a)
        line.addLine(to: b)
        ctx.stroke(line, with: .color(.black.opacity(0.6)), lineWidth: 4)
        ctx.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 2, dash: [6, 3]))
        for p in [a, b] {
            var cross = Path()
            cross.move(to: CGPoint(x: p.x - 8, y: p.y)); cross.addLine(to: CGPoint(x: p.x + 8, y: p.y))
            cross.move(to: CGPoint(x: p.x, y: p.y - 8)); cross.addLine(to: CGPoint(x: p.x, y: p.y + 8))
            ctx.stroke(cross, with: .color(color), lineWidth: 2)
            ctx.stroke(Path(ellipseIn: CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8)), with: .color(color), lineWidth: 1.5)
        }
        let mid = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2 - 14)
        let text = ctx.resolve(Text(label).font(.system(size: 12, weight: .semibold).monospacedDigit()).foregroundColor(.black))
        let size = text.measure(in: CGSize(width: 400, height: 40))
        let box = CGRect(x: mid.x - size.width / 2 - 5, y: mid.y - size.height / 2 - 2, width: size.width + 10, height: size.height + 4)
        ctx.fill(Path(roundedRect: box, cornerRadius: 4), with: .color(color))
        ctx.draw(text, at: mid)
    }
}

/// The numbers of the current measurement, shown in a box at the top right of the 2D view.
struct MeasurePanel: View {
    @EnvironmentObject var model: BoardModel
    @EnvironmentObject var viewport: Viewport

    var body: some View {
        if model.measuring {
            let units = model.units
            VStack(alignment: .leading, spacing: 4) {
                Label("Measure", systemImage: "ruler").font(.headline)
                if let m = model.measurement {
                    let end = m.end ?? viewport.hover.map { model.snapped($0, radius: 8 / viewport.scale) }
                    row("Start", xy(m.start))
                    if let end {
                        let n = MeasureNumbers(start: m.start, end: end)
                        row("End", xy(end))
                        row("Distance", units.format(n.distance))
                        row("ΔX / ΔY", "\(units.format(n.dx, withUnit: false)) / \(units.format(n.dy, withUnit: false))")
                        row("Angle", String(format: "%.2f°", n.angle))
                    }
                    Text(m.end == nil ? "Click the end point." : "Click to start a new measurement.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("Click the start point. Points snap to pad and via centers.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text("Esc or the Measure button ends it. Coordinates from the origin, Y up, angle counterclockwise from +X.")
                    .font(.caption2).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.callout.monospacedDigit())
            .padding(10)
            .frame(width: 290, alignment: .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
            .padding(model.showRulers ? BoardCanvasView.rulerSize + 8 : 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        }
    }

    private func xy(_ p: Point) -> String {
        let units = model.units, o = model.userOrigin
        return "X \(units.format(p.x - o.x, withUnit: false))  Y \(units.format(o.y - p.y, withUnit: false))"
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).foregroundStyle(.secondary).frame(width: 70, alignment: .leading)
            Text(value).textSelection(.enabled)
        }
    }
}
