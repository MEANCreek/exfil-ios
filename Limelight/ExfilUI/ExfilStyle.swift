//
//  ExfilStyle.swift
//  Exfil
//
//  Exfil's olive / khaki look for the SwiftUI screens (the remote play guide
//  and the speed test): colours, fonts, the stash-grid background and corner brackets.
//

import SwiftUI

enum GS {
    static let khaki = Color(red: 0.74, green: 0.69, blue: 0.54)
    static let bone = Color(red: 0.82, green: 0.80, blue: 0.71)
    static let flare = Color(red: 0.47, green: 1.00, blue: 0.43)
    static let bad = Color(red: 0.95, green: 0.40, blue: 0.33)
    static let ink = Color(red: 0.08, green: 0.08, blue: 0.06)
    static let card = Color(white: 1, opacity: 0.05)
    static let line = khaki.opacity(0.22)

    static func din(_ size: CGFloat) -> Font { .custom("Rajdhani-Bold", size: size * 1.06) }
    static func body(_ size: CGFloat) -> Font { .custom("Rajdhani-SemiBold", size: size * 1.06) }

    static var background: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.10, green: 0.10, blue: 0.088),
                                    Color(red: 0.055, green: 0.055, blue: 0.05),
                                    Color(red: 0.025, green: 0.025, blue: 0.022)],
                           startPoint: .top, endPoint: .bottom)
            // Faint stash grid, like the rest of Exfil
            Canvas { ctx, size in
                var path = Path()
                let cell: CGFloat = 34
                var x: CGFloat = 0.5
                while x < size.width { path.move(to: CGPoint(x: x, y: 0)); path.addLine(to: CGPoint(x: x, y: size.height)); x += cell }
                var y: CGFloat = 0.5
                while y < size.height { path.move(to: CGPoint(x: 0, y: y)); path.addLine(to: CGPoint(x: size.width, y: y)); y += cell }
                ctx.stroke(path, with: .color(.white.opacity(0.035)), lineWidth: 1)
            }
        }
        .ignoresSafeArea()
    }

    static let corner: CGFloat = 3
}

/// Small L-shaped marks on each corner of a panel
struct GSBrackets: Shape {
    var length: CGFloat = 10
    func path(in r: CGRect) -> Path {
        var p = Path()
        let L = min(length, min(r.width, r.height) / 4), i: CGFloat = 0.75
        let a = r.insetBy(dx: i, dy: i)
        p.move(to: CGPoint(x: a.minX, y: a.minY + L)); p.addLine(to: CGPoint(x: a.minX, y: a.minY)); p.addLine(to: CGPoint(x: a.minX + L, y: a.minY))
        p.move(to: CGPoint(x: a.maxX - L, y: a.minY)); p.addLine(to: CGPoint(x: a.maxX, y: a.minY)); p.addLine(to: CGPoint(x: a.maxX, y: a.minY + L))
        p.move(to: CGPoint(x: a.maxX, y: a.maxY - L)); p.addLine(to: CGPoint(x: a.maxX, y: a.maxY)); p.addLine(to: CGPoint(x: a.maxX - L, y: a.maxY))
        p.move(to: CGPoint(x: a.minX + L, y: a.maxY)); p.addLine(to: CGPoint(x: a.minX, y: a.maxY)); p.addLine(to: CGPoint(x: a.minX, y: a.maxY - L))
        return p
    }
}
