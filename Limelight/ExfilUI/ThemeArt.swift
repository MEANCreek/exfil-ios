//
//  ThemeArt.swift
//  Exfil
//
//  Each theme's own backdrop, drawn in code: map contours (Tactical), soft light
//  over a dot grid (Clean), a horizon grid (Neon) and firelight with sparks (Ember).
//  It sits behind the app's screens, on the theme tiles, and on the trackpad until
//  a photo is chosen.
//

import SwiftUI
import UIKit

@objc(ExfilThemeArtView)
final class ExfilThemeArtView: UIView {
    /// Nil follows the look in effect
    private let theme: ExfilSkin?
    private let strength: CGFloat
    /// Less than 1 fits more of the picture into a small space (the theme tiles)
    @objc var detail: CGFloat = 1 { didSet { refresh() } }
    private var drawn: CGSize = .zero
    private var pending: DispatchWorkItem?

    private static let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 10
        return c
    }()

    init(theme: ExfilSkin?, strength: CGFloat) {
        self.theme = theme
        self.strength = strength
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        clipsToBounds = true
        layer.contentsGravity = .resizeAspectFill
    }

    /// The look in effect; fainter behind things you read
    @objc convenience init(strength: CGFloat) { self.init(theme: nil, strength: strength) }
    @objc convenience init(skin: ExfilSkin, strength: CGFloat) { self.init(theme: skin, strength: strength) }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Draw again, e.g. after the accent colour changed
    @objc func refresh() {
        drawn = .zero
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = CGSize(width: bounds.width.rounded(), height: bounds.height.rounded())
        guard size.width > 1, size.height > 1, size != drawn else { return }
        pending?.cancel()
        if drawn == .zero {
            render(size)
            return
        }
        // While it's being resized (the tray dragged, the phone turned) the picture stretches, then is redrawn
        let work = DispatchWorkItem { [weak self] in self?.render(size) }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    private func render(_ size: CGSize) {
        drawn = size
        let skin = theme ?? Utils.exfilSkin()
        let accent: UIColor = theme == nil ? Utils.exfilKhaki() : Utils.exfilAccent(for: skin)
        let key = "\(skin.rawValue)|\(accent)|\(size.width)x\(size.height)|\(strength)|\(detail)" as NSString
        let image: UIImage
        if let kept = Self.cache.object(forKey: key) {
            image = kept
        } else {
            let format = UIGraphicsImageRendererFormat.preferred()
            format.opaque = false
            format.scale = detail < 1 ? max(1, traitCollection.displayScale) : min(2, max(1, traitCollection.displayScale))
            image = UIGraphicsImageRenderer(size: size, format: format).image { r in
                r.cgContext.setAlpha(strength)
                r.cgContext.beginTransparencyLayer(auxiliaryInfo: nil)
                r.cgContext.scaleBy(x: detail, y: detail)
                ThemeArt.draw(skin, accent: accent, in: CGRect(x: 0, y: 0, width: size.width / detail, height: size.height / detail), r.cgContext)
                r.cgContext.endTransparencyLayer()
            }
            Self.cache.setObject(image, forKey: key)
        }
        layer.contentsScale = image.scale
        layer.contents = image.cgImage
    }
}

/// The same backdrop for the SwiftUI screens
struct ThemeArtBackdrop: UIViewRepresentable {
    var strength: CGFloat = 0.28   // there is text to read on top
    func makeUIView(context: Context) -> ExfilThemeArtView { ExfilThemeArtView(strength: strength) }
    func updateUIView(_ view: ExfilThemeArtView, context: Context) {}
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: ExfilThemeArtView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
}

private enum ThemeArt {
    static func draw(_ skin: ExfilSkin, accent: UIColor, in r: CGRect, _ c: CGContext) {
        switch skin {
        case .clean: clean(accent, r, c)
        case .neon: neon(accent, r, c)
        case .ember: ember(accent, r, c)
        default: tactical(accent, r, c)
        }
    }

    /// The same sparks every time
    private struct Dice {
        var state: UInt64
        mutating func roll() -> CGFloat {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return CGFloat((state >> 33) % 10_000) / 10_000
        }
    }

    private static func glow(_ color: UIColor, _ alpha: CGFloat, at p: CGPoint, radius: CGFloat, squash: CGFloat = 1, _ c: CGContext) {
        let colors = [color.withAlphaComponent(alpha).cgColor, color.withAlphaComponent(alpha * 0.35).cgColor, color.withAlphaComponent(0).cgColor]
        guard let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: [0, 0.45, 1]) else { return }
        c.saveGState()
        c.translateBy(x: p.x, y: p.y)
        c.scaleBy(x: 1, y: squash)
        c.drawRadialGradient(g, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: radius, options: [])
        c.restoreGState()
    }

    // MARK: Tactical: a contour map with grid references

    private static func tactical(_ accent: UIColor, _ r: CGRect, _ c: CGContext) {
        glow(accent, 0.16, at: CGPoint(x: r.width * 0.78, y: r.height * 0.1), radius: max(r.width, r.height) * 0.75, c)

        func height(_ x: CGFloat, _ y: CGFloat) -> CGFloat {
            sin(x / 74 + 0.6) + sin(y / 58 - 0.4) + 0.8 * sin((x + y) / 96 + 1.1) + 0.55 * sin((x - 1.6 * y) / 67)
        }
        let step: CGFloat = 8
        let cols = Int(r.width / step) + 2, rows = Int(r.height / step) + 2
        let field = (0..<rows).map { j in (0..<cols).map { i in height(CGFloat(i) * step, CGFloat(j) * step) } }
        c.setLineCap(.round)
        for (n, level) in stride(from: CGFloat(-2.8), through: 2.8, by: 0.4).enumerated() {
            let path = CGMutablePath()
            for j in 0..<(rows - 1) {
                for i in 0..<(cols - 1) {
                    let a = field[j][i], b = field[j][i + 1], d = field[j + 1][i + 1], e = field[j + 1][i]
                    let x = CGFloat(i) * step, y = CGFloat(j) * step
                    var cut: [CGPoint] = []
                    if (a < level) != (b < level) { cut.append(CGPoint(x: x + step * (level - a) / (b - a), y: y)) }
                    if (b < level) != (d < level) { cut.append(CGPoint(x: x + step, y: y + step * (level - b) / (d - b))) }
                    if (d < level) != (e < level) { cut.append(CGPoint(x: x + step * (level - e) / (d - e), y: y + step)) }
                    if (e < level) != (a < level) { cut.append(CGPoint(x: x, y: y + step * (level - a) / (e - a))) }
                    for k in stride(from: 0, to: cut.count - 1, by: 2) {
                        path.move(to: cut[k])
                        path.addLine(to: cut[k + 1])
                    }
                }
            }
            // Every fourth line is heavier, as on a map
            c.setStrokeColor(accent.withAlphaComponent(n % 4 == 0 ? 0.3 : 0.15).cgColor)
            c.setLineWidth(n % 4 == 0 ? 1.1 : 0.7)
            c.addPath(path)
            c.strokePath()
        }

        let cell: CGFloat = 96
        c.setStrokeColor(accent.withAlphaComponent(0.34).cgColor)
        c.setLineWidth(1)
        for x in stride(from: cell / 2, to: r.width, by: cell) {
            for y in stride(from: cell / 2, to: r.height, by: cell) {
                c.move(to: CGPoint(x: x - 4, y: y)); c.addLine(to: CGPoint(x: x + 4, y: y))
                c.move(to: CGPoint(x: x, y: y - 4)); c.addLine(to: CGPoint(x: x, y: y + 4))
            }
        }
        c.strokePath()
    }

    // MARK: Clean: daylight through frosted glass

    private static func clean(_ accent: UIColor, _ r: CGRect, _ c: CGContext) {
        let far = max(r.width, r.height)
        let violet = UIColor(red: 0.52, green: 0.44, blue: 1, alpha: 1), teal = UIColor(red: 0.25, green: 0.78, blue: 0.86, alpha: 1)
        glow(accent, 0.34, at: CGPoint(x: r.width * 0.88, y: 0), radius: far * 0.7, c)
        glow(violet, 0.22, at: CGPoint(x: 0, y: r.height * 0.95), radius: far * 0.62, c)
        glow(teal, 0.10, at: CGPoint(x: r.width * 0.45, y: r.height * 0.45), radius: far * 0.4, c)
        let gap: CGFloat = 18
        for x in stride(from: gap / 2, to: r.width, by: gap) {
            for y in stride(from: gap / 2, to: r.height, by: gap) {
                // Brighter toward the light
                let near = 1 - min(1, hypot(x - r.width * 0.88, y) / far)
                c.setFillColor(UIColor.white.withAlphaComponent(0.05 + 0.15 * near).cgColor)
                c.fillEllipse(in: CGRect(x: x - 0.8, y: y - 0.8, width: 1.6, height: 1.6))
            }
        }
    }

    // MARK: Neon: night drive

    private static func neon(_ accent: UIColor, _ r: CGRect, _ c: CGContext) {
        let magenta = UIColor(red: 1, green: 0.25, blue: 0.72, alpha: 1)
        let horizon = (r.height * 0.72).rounded(), mid = r.width / 2
        let sun = min(r.width, r.height) * 0.21

        glow(magenta, 0.3, at: CGPoint(x: mid, y: horizon), radius: max(r.width * 0.6, sun * 2), squash: 0.5, c)

        // The sun, sliced, setting behind the horizon
        c.saveGState()
        c.clip(to: CGRect(x: 0, y: 0, width: r.width, height: horizon))
        for k in 0..<7 {
            let top = horizon - sun + sun * CGFloat(k) / 7
            c.addRect(CGRect(x: mid - sun, y: top, width: sun * 2, height: sun / 7 * (1 - 0.09 * CGFloat(k))))
        }
        c.clip()
        c.addEllipse(in: CGRect(x: mid - sun, y: horizon - sun, width: sun * 2, height: sun * 2))
        c.clip()
        if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                              colors: [UIColor(red: 1, green: 0.62, blue: 0.4, alpha: 0.42).cgColor, magenta.withAlphaComponent(0.42).cgColor] as CFArray, locations: [0, 1]) {
            c.drawLinearGradient(g, start: CGPoint(x: 0, y: horizon - sun), end: CGPoint(x: 0, y: horizon), options: [])
        }
        c.restoreGState()

        var dice = Dice(state: 11)
        for _ in 0..<Int(r.width * horizon / 5200) {
            let p = CGPoint(x: dice.roll() * r.width, y: dice.roll() * horizon * 0.8), s = 0.8 + dice.roll()
            c.setFillColor(UIColor.white.withAlphaComponent(0.12 + 0.3 * dice.roll()).cgColor)
            c.fillEllipse(in: CGRect(x: p.x, y: p.y, width: s, height: s))
        }

        // The floor runs to the horizon
        c.saveGState()
        c.clip(to: CGRect(x: 0, y: horizon, width: r.width, height: r.height - horizon))
        c.setLineWidth(1)
        let depth = r.height - horizon
        for k in 1...9 {
            let t = CGFloat(k) / 9, y = horizon + depth * t * t
            c.setStrokeColor(accent.withAlphaComponent(0.12 + 0.28 * t).cgColor)
            c.move(to: CGPoint(x: 0, y: y)); c.addLine(to: CGPoint(x: r.width, y: y))
            c.strokePath()
        }
        c.setStrokeColor(accent.withAlphaComponent(0.24).cgColor)
        let reach = max(r.width, depth * 2)
        for k in -14...14 {
            let x = CGFloat(k) / 14
            c.move(to: CGPoint(x: mid + x * reach * 0.55, y: horizon))
            c.addLine(to: CGPoint(x: mid + x * reach * 2.4, y: r.height))
        }
        c.strokePath()
        c.restoreGState()

        c.setFillColor(accent.withAlphaComponent(0.7).cgColor)
        c.fill(CGRect(x: 0, y: horizon - 0.5, width: r.width, height: 1))
    }

    // MARK: Ember: a fire just out of sight

    private static func ember(_ accent: UIColor, _ r: CGRect, _ c: CGContext) {
        let red = UIColor(red: 0.93, green: 0.28, blue: 0.1, alpha: 1)
        let far = max(r.width, r.height)
        glow(red, 0.42, at: CGPoint(x: r.width * 0.3, y: r.height * 1.08), radius: far * 0.75, squash: 0.7, c)
        glow(accent, 0.34, at: CGPoint(x: r.width * 0.66, y: r.height * 1.12), radius: far * 0.55, squash: 0.75, c)
        var dice = Dice(state: 77)
        for _ in 0..<min(140, max(18, Int(r.width * r.height / 3600))) {
            let up = dice.roll(), x = dice.roll() * r.width
            // Most of them low, close to the fire; they cool and shrink as they rise
            let y = r.height * (1 - up * up * 0.5 - up * 0.45)
            let size = (0.8 + 2.2 * dice.roll()) * (1.1 - 0.6 * up), heat = (1 - up) * 0.55 + 0.2
            let color = dice.roll() > 0.35 ? accent : red
            if size > 1.8 { glow(color, heat * 0.5, at: CGPoint(x: x, y: y), radius: size * 4, c) }
            c.setFillColor(color.withAlphaComponent(heat).cgColor)
            c.fillEllipse(in: CGRect(x: x - size / 2, y: y - size / 2, width: size, height: size * (1 + 0.5 * dice.roll())))
        }
    }
}
