import AppKit
@preconcurrency import CoreGraphics
import SwiftUI

public enum ModaIconName: String, CaseIterable, Hashable, Sendable {
    case search, x, check, minus, plus, chevronDown, chevronRight, chevronLeft, chevronUp
    case settings, trash, copy, clipboard, folder, file, image, crop
    case eye, eyeOff, shield, lock, alertTriangle, info, checkCircle
    case refresh, download, externalLink, terminal
    case sparkles, layers, layoutGrid, sliders
    case bell, power, cpu, keyboard, globe, sun, moon, helpCircle

    /// Vector path drawn strictly on a `0 0 24 24` y-down Lucide wireframe grid.
    public var cgPath: CGPath {
        Self.cachedCGPaths[self]?.path ?? makeCGPath()
    }

    private struct CachedIconPath: @unchecked Sendable {
        let path: CGPath
    }

    private static let cachedCGPaths: [ModaIconName: CachedIconPath] = {
        var paths: [ModaIconName: CachedIconPath] = [:]
        paths.reserveCapacity(ModaIconName.allCases.count)
        for name in ModaIconName.allCases {
            paths[name] = CachedIconPath(path: name.makeCGPath())
        }
        return paths
    }()

    private func makeCGPath() -> CGPath {
        let p = CGMutablePath()
        switch self {
        case .search: p.circ(11, 11, 7.5); p.line(20.5, 20.5, 16.3, 16.3)
        case .x: p.line(18, 6, 6, 18); p.line(6, 6, 18, 18)
        case .check: p.poly([(20, 6), (9, 17), (4, 12)])
        case .minus: p.line(5, 12, 19, 12)
        case .plus: p.line(12, 5, 12, 19); p.line(5, 12, 19, 12)
        case .chevronDown: p.poly([(6, 9), (12, 15), (18, 9)])
        case .chevronRight: p.poly([(9, 18), (15, 12), (9, 6)])
        case .chevronLeft: p.poly([(15, 18), (9, 12), (15, 6)])
        case .chevronUp: p.poly([(18, 15), (12, 9), (6, 15)])
        case .settings:
            p.circ(12, 12, 3)
            var pts: [(CGFloat, CGFloat)] = []
            for k in 0..<8 {
                let c = CGFloat(k) * .pi / 4
                let vw: CGFloat = .pi / 16, tw: CGFloat = .pi / 20
                for (a, r) in [(c - vw, CGFloat(7.0)), (c - tw, 9.5), (c + tw, 9.5), (c + vw, 7.0)] {
                    pts.append((12 + cos(a) * r, 12 + sin(a) * r))
                }
            }
            p.poly(pts, close: true)
        case .trash:
            p.line(3, 6, 21, 6); p.poly([(8, 6), (8, 4), (16, 4), (16, 6)])
            p.poly([(19, 6), (19, 19), (17.5, 20.5), (6.5, 20.5), (5, 19), (5, 6)])
            p.line(10, 11, 10, 17); p.line(14, 11, 14, 17)
        case .copy:
            p.rrect(8, 8, 13.5, 13.5, 2)
            p.poly([(4, 16), (3, 15), (3, 4.5), (4.5, 3), (15, 3), (16, 4)])
        case .clipboard:
            p.rrect(8, 2.5, 8, 4, 1)
            p.poly([(16, 4.5), (18.5, 4.5), (20, 6), (20, 19.5), (18.5, 21), (5.5, 21), (4, 19.5), (4, 6), (5.5, 4.5), (8, 4.5)])
        case .folder:
            p.poly([(3, 6), (4.5, 4.5), (9.5, 4.5), (11.5, 7), (19.5, 7), (21, 8.5), (21, 18.5), (19.5, 20), (4.5, 20), (3, 18.5)], close: true)
        case .file:
            p.poly([(14, 2.5), (20, 8.5), (20, 20), (18.5, 21.5), (5.5, 21.5), (4, 20), (4, 4), (5.5, 2.5)], close: true)
            p.poly([(14, 2.5), (14, 8.5), (20, 8.5)])
        case .image: p.rrect(3, 3, 18, 18, 2); p.circ(9, 9, 2); p.poly([(21, 15), (16, 10), (5, 21)])
        case .crop:
            p.poly([(6, 2.5), (6, 16.5), (7.5, 18), (21.5, 18)])
            p.poly([(18, 21.5), (18, 7.5), (16.5, 6), (2.5, 6)])
        case .eye:
            p.move(to: CGPoint(x: 2.5, y: 12))
            p.addQuadCurve(to: CGPoint(x: 21.5, y: 12), control: CGPoint(x: 12, y: 4.5))
            p.addQuadCurve(to: CGPoint(x: 2.5, y: 12), control: CGPoint(x: 12, y: 19.5))
            p.circ(12, 12, 3)
        case .eyeOff:
            p.move(to: CGPoint(x: 2.5, y: 12))
            p.addQuadCurve(to: CGPoint(x: 21.5, y: 12), control: CGPoint(x: 12, y: 4.5))
            p.addQuadCurve(to: CGPoint(x: 2.5, y: 12), control: CGPoint(x: 12, y: 19.5))
            p.circ(12, 12, 3); p.line(3, 3, 21, 21)
        case .shield:
            p.move(to: CGPoint(x: 12, y: 21.5))
            p.addCurve(to: CGPoint(x: 4, y: 13), control1: CGPoint(x: 8, y: 19.5), control2: CGPoint(x: 4, y: 16.8))
            p.poly([(4, 6), (12, 2.5), (20, 6), (20, 13)], move: false)
            p.addCurve(to: CGPoint(x: 12, y: 21.5), control1: CGPoint(x: 20, y: 16.8), control2: CGPoint(x: 16, y: 19.5))
            p.closeSubpath()
        case .lock: p.rrect(3.5, 11, 17, 10.5, 2); p.line(8, 11, 8, 7); p.arcDeg(12, 7, 4, 180, 360); p.line(16, 7, 16, 11)
        case .alertTriangle: p.poly([(12, 3), (21, 19.5), (3, 19.5)], close: true); p.line(12, 9, 12, 13.5); p.dot(12, 16.5)
        case .info: p.circ(12, 12, 9.5); p.line(12, 16, 12, 11.5); p.dot(12, 8)
        case .checkCircle: p.circ(12, 12, 9.5); p.poly([(8.5, 12.2), (11, 14.7), (15.5, 9.5)])
        case .refresh:
            p.arcDeg(12, 12, 7.8, 205, 340, move: true); p.poly([(19.3, 5.5), (19.3, 9.3), (15.6, 9.3)])
            p.arcDeg(12, 12, 7.8, 25, 160, move: true); p.poly([(4.7, 18.5), (4.7, 14.7), (8.4, 14.7)])
        case .download:
            p.poly([(21, 15), (21, 19), (19.5, 20.5), (4.5, 20.5), (3, 19), (3, 15)])
            p.poly([(7, 10), (12, 15), (17, 10)]); p.line(12, 15, 12, 3)
        case .externalLink:
            p.poly([(15, 3), (21, 3), (21, 9)]); p.line(10, 14, 21, 3)
            p.poly([(18, 13), (18, 19.5), (16.5, 21), (4.5, 21), (3, 19.5), (3, 7.5), (4.5, 6), (11, 6)])
        case .terminal: p.poly([(4, 17), (10, 11), (4, 5)]); p.line(12, 19, 20, 19)
        case .sparkles:
            p.move(to: CGPoint(x: 10.5, y: 4))
            p.addQuadCurve(to: CGPoint(x: 18, y: 12), control: CGPoint(x: 11.2, y: 11.2))
            p.addQuadCurve(to: CGPoint(x: 10.5, y: 20), control: CGPoint(x: 11.2, y: 12.8))
            p.addQuadCurve(to: CGPoint(x: 3, y: 12), control: CGPoint(x: 9.8, y: 12.8))
            p.addQuadCurve(to: CGPoint(x: 10.5, y: 4), control: CGPoint(x: 9.8, y: 11.2))
            p.closeSubpath(); p.line(19, 3, 19, 7); p.line(17, 5, 21, 5); p.dot(19, 18)
        case .layers:
            p.poly([(12, 2.5), (21.5, 7.5), (12, 12.5), (2.5, 7.5)], close: true)
            p.poly([(2.5, 12.5), (12, 17.5), (21.5, 12.5)]); p.poly([(2.5, 16.5), (12, 21.5), (21.5, 16.5)])
        case .layoutGrid: p.rrect(3, 3, 7, 7, 1.2); p.rrect(14, 3, 7, 7, 1.2); p.rrect(14, 14, 7, 7, 1.2); p.rrect(3, 14, 7, 7, 1.2)
        case .sliders:
            p.line(21, 4.5, 14, 4.5); p.line(10, 4.5, 3, 4.5); p.line(14, 2.5, 14, 6.5)
            p.line(21, 12, 12, 12); p.line(8, 12, 3, 12); p.line(8, 10, 8, 14)
            p.line(21, 19.5, 16, 19.5); p.line(12, 19.5, 3, 19.5); p.line(16, 17.5, 16, 21.5)
        case .bell:
            p.move(to: CGPoint(x: 6, y: 10)); p.arcDeg(12, 10, 6, 180, 360)
            p.poly([(18, 14.5), (20.5, 17), (3.5, 17), (6, 14.5)], close: true, move: false)
            p.arcDeg(12, 19, 2, 15, 165, move: true)
        case .power: p.line(12, 3, 12, 11); p.arcDeg(12, 13, 7.5, -45, 225, move: true)
        case .cpu:
            p.rrect(5, 5, 14, 14, 2); p.rrect(9, 9, 6, 6, 1)
            for c: CGFloat in [9, 15] { p.line(c, 5, c, 2.5); p.line(c, 19, c, 21.5); p.line(5, c, 2.5, c); p.line(19, c, 21.5, c) }
        case .keyboard:
            p.rrect(2.5, 5, 19, 14, 2); p.line(8, 15.5, 16, 15.5)
            for x: CGFloat in [6.5, 10.2, 13.8, 17.5] { p.dot(x, 9); p.dot(x, 12.2) }
        case .globe: p.circ(12, 12, 9.5); p.line(2.5, 12, 21.5, 12); p.addEllipse(in: CGRect(x: 8, y: 2.5, width: 8, height: 19))
        case .sun:
            p.circ(12, 12, 4)
            for i in 0..<8 { let a = CGFloat(i) * .pi / 4; p.line(12 + cos(a) * 6.8, 12 + sin(a) * 6.8, 12 + cos(a) * 9.5, 12 + sin(a) * 9.5) }
        case .moon:
            p.arcDeg(12, 12, 8.5, 15, 285, move: true)
            p.addQuadCurve(to: CGPoint(x: 20.21, y: 14.20), control: CGPoint(x: 10.0, y: 13.8)); p.closeSubpath()
        case .helpCircle:
            p.circ(12, 12, 9.5); p.move(to: CGPoint(x: 9.2, y: 9.3))
            p.addCurve(to: CGPoint(x: 14.8, y: 9.3), control1: CGPoint(x: 9.6, y: 6.4), control2: CGPoint(x: 14.4, y: 6.4))
            p.addCurve(to: CGPoint(x: 12, y: 13.4), control1: CGPoint(x: 14.8, y: 11.4), control2: CGPoint(x: 12, y: 11.6))
            p.dot(12, 16.7)
        }
        return p.copy() ?? p
    }
}

private extension CGMutablePath {
    func line(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat) { move(to: CGPoint(x: x1, y: y1)); addLine(to: CGPoint(x: x2, y: y2)) }
    func dot(_ x: CGFloat, _ y: CGFloat) { line(x, y, x + 0.01, y) }
    func poly(_ pts: [(CGFloat, CGFloat)], close: Bool = false, move: Bool = true) {
        guard let first = pts.first else { return }
        if move { self.move(to: CGPoint(x: first.0, y: first.1)) } else { addLine(to: CGPoint(x: first.0, y: first.1)) }
        for pt in pts.dropFirst() { addLine(to: CGPoint(x: pt.0, y: pt.1)) }
        if close { closeSubpath() }
    }
    func rrect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) { addRoundedRect(in: CGRect(x: x, y: y, width: w, height: h), cornerWidth: r, cornerHeight: r) }
    func circ(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat) { addEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2)) }
    func arcDeg(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat, _ start: CGFloat, _ end: CGFloat, move: Bool = false) {
        let s = start * .pi / 180, e = end * .pi / 180
        if move { self.move(to: CGPoint(x: cx + cos(s) * r, y: cy + sin(s) * r)) }
        addArc(center: CGPoint(x: cx, y: cy), radius: r, startAngle: s, endAngle: e, clockwise: false)
    }
}

private struct ModaIconShape: Shape {
    let name: ModaIconName
    func path(in rect: CGRect) -> Path {
        let scale = min(rect.width, rect.height) / ModaIcon.gridSize
        var t = CGAffineTransform(translationX: rect.midX - 12 * scale, y: rect.midY - 12 * scale).scaledBy(x: scale, y: scale)
        return name.cgPath.copy(using: &t).map(Path.init) ?? Path()
    }
}

public struct ModaIcon: View {
    nonisolated public static let gridSize: CGFloat = 24
    public let name: ModaIconName
    public let size: CGFloat
    public let strokeWidth: CGFloat
    public let color: Color?

    public init(_ name: ModaIconName, size: CGFloat = 16, strokeWidth: CGFloat = 2.0, color: Color? = nil) {
        self.name = name; self.size = max(1, size); self.strokeWidth = max(0.5, strokeWidth); self.color = color
    }

    public var body: some View {
        let style = StrokeStyle(lineWidth: strokeWidth * (size / Self.gridSize), lineCap: .round, lineJoin: .round)
        let shape = ModaIconShape(name: name)
        Group { if let color { shape.stroke(color, style: style) } else { shape.stroke(style: style) } }
            .frame(width: size, height: size).accessibilityHidden(true)
    }
}

public enum ModaIconRenderer {
    public static func nsImage(for name: ModaIconName, size: CGFloat = 16, strokeWidth: CGFloat = 2.0, color: NSColor? = nil, template: Bool? = nil) -> NSImage {
        let side = max(1, size), stroke = max(0.5, strokeWidth), isTemplate = template ?? (color == nil)
        let ink: NSColor = isTemplate ? .black : (color ?? .labelColor)
        let path = name.cgPath
        let image = NSImage(size: NSSize(width: side, height: side), flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let scale = min(rect.width, rect.height) / ModaIcon.gridSize
            ctx.saveGState()
            ctx.translateBy(x: rect.midX - 12 * scale, y: rect.midY - 12 * scale)
            ctx.scaleBy(x: scale, y: scale)
            ctx.addPath(path); ctx.setStrokeColor(ink.cgColor); ctx.setLineWidth(stroke)
            ctx.setLineCap(.round); ctx.setLineJoin(.round); ctx.strokePath()
            ctx.restoreGState()
            return true
        }
        image.isTemplate = isTemplate
        return image
    }
}
