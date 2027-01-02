//
//  ExfilStyle.swift
//  Exfil
//
//  Exfil's olive / khaki look for the SwiftUI screens (the remote play guide
//  and the speed test): colours, fonts, the stash-grid background and corner brackets.
//

import SwiftUI

enum GS {
    // Colours and lettering follow the chosen skin (Settings → Skin)
    static var khaki: Color { Color(uiColor: Utils.exfilKhaki()) }
    static var bone: Color { Color(uiColor: Utils.exfilBone()) }
    static var flare: Color { Color(uiColor: Utils.exfilFlare()) }
    static let bad = Color(red: 0.95, green: 0.40, blue: 0.33)
    static var ink: Color { Color(uiColor: Utils.exfilInk()) }
    static let card = Color(white: 1, opacity: 0.06)
    static var line: Color { Color(uiColor: Utils.exfilLineColor()) }

    static func din(_ size: CGFloat) -> Font { Font(Utils.exfilFont(ofSize: size)) }
    static func body(_ size: CGFloat) -> Font { Font(Utils.exfilBodyFont(ofSize: size)) }

    static var background: some View {
        ZStack {
            LinearGradient(colors: [Color(uiColor: Utils.exfilSurface()),
                                    Color(uiColor: Utils.exfilBarColor()),
                                    Color.black],
                           startPoint: .top, endPoint: .bottom)
            // A soft glow from the top, and the theme's artwork
            RadialGradient(colors: [khaki.opacity(0.10), .clear], center: .top, startRadius: 0, endRadius: 520)
            ThemeArtBackdrop()
        }
        .ignoresSafeArea()
    }

    static var corner: CGFloat { Utils.exfilCorner() }
    static var smallCorner: CGFloat { Utils.exfilSmallCorner() }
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
