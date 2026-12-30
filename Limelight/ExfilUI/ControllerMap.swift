//
//  ControllerMap.swift
//  Exfil
//
//  A picture of an Xbox or PlayStation controller with what every button
//  does in the game: in a raid, while holding View, and in the inventory.
//  It reads the live bindings, so remapped buttons show up here too.
//

import SwiftUI
import GameController

@objc(ControllerMapLauncher)
final class ControllerMapLauncher: NSObject {
    @objc static func makeViewController() -> UIViewController {
        let host = UIHostingController(rootView: ControllerMapView())
        host.modalPresentationStyle = .pageSheet
        host.overrideUserInterfaceStyle = .dark
        if let sheet = host.sheetPresentationController {
            sheet.detents = [.large()]
            sheet.prefersGrabberVisible = true
        }
        return host
    }
}

enum PadFamily: Int, CaseIterable {
    case xbox, playstation

    /// The family of the first connected controller, Xbox-style if none or unknown
    static var connected: PadFamily {
        for c in GCController.controllers() {
            guard let pad = c.extendedGamepad else { continue }
            if pad is GCDualSenseGamepad || pad is GCDualShockGamepad { return .playstation }
            return .xbox
        }
        return .xbox
    }

    static var connectedName: String? {
        GCController.controllers().first(where: { $0.extendedGamepad != nil })?.vendorName
    }
}

/// One control on the pad: where it sits in a 400 × 250 drawing, and what it's called
struct PadControl: Identifiable {
    let id: String
    let glyph: String
    let name: String
    let anchor: CGPoint

    var leftSide: Bool { anchor.x < 200 }

    static func all(_ f: PadFamily) -> [PadControl] {
        let ps = f == .playstation
        func c(_ id: String, _ xbox: (String, String), _ play: (String, String), _ x: CGFloat, _ y: CGFloat, ps px: CGFloat? = nil, _ py: CGFloat? = nil) -> PadControl {
            let (glyph, name) = ps ? play : xbox
            return PadControl(id: id, glyph: glyph, name: name,
                              anchor: CGPoint(x: ps ? (px ?? x) : x, y: ps ? (py ?? y) : y))
        }
        return [
            c("LT", ("lt.rectangle.roundedtop", "LT"), ("l2.rectangle.roundedtop", "L2"), 92, 14),
            c("RT", ("rt.rectangle.roundedtop", "RT"), ("r2.rectangle.roundedtop", "R2"), 308, 14),
            c("LB", ("lb.rectangle.roundedbottom", "LB"), ("l1.rectangle.roundedbottom", "L1"), 104, 40),
            c("RB", ("rb.rectangle.roundedbottom", "RB"), ("r1.rectangle.roundedbottom", "R1"), 296, 40),
            c("LS", ("l.joystick", "Left stick"), ("l.joystick", "Left stick"), 112, 92, ps: 156, 152),
            c("L3", ("l.joystick.press.down", "L3"), ("l.joystick.press.down", "L3"), 112, 92, ps: 156, 152),
            c("RS", ("r.joystick", "Right stick"), ("r.joystick", "Right stick"), 246, 150, ps: 244, 152),
            c("R3", ("r.joystick.press.down", "R3"), ("r.joystick.press.down", "R3"), 246, 150, ps: 244, 152),
            c("UP", ("dpad.up.filled", "D-pad up"), ("dpad.up.filled", "D-pad up"), 156, 128, ps: 108, 74),
            c("LEFT", ("dpad.left.filled", "D-pad left"), ("dpad.left.filled", "D-pad left"), 138, 146, ps: 90, 92),
            c("RIGHT", ("dpad.right.filled", "D-pad right"), ("dpad.right.filled", "D-pad right"), 174, 146, ps: 126, 92),
            c("DOWN", ("dpad.down.filled", "D-pad down"), ("dpad.down.filled", "D-pad down"), 156, 164, ps: 108, 110),
            c("Y", ("y.circle", "Y"), ("triangle.circle", "Triangle"), 292, 70),
            c("X", ("x.circle", "X"), ("square.circle", "Square"), 268, 94),
            c("B", ("b.circle", "B"), ("circle.circle", "Circle"), 316, 94),
            c("A", ("a.circle", "A"), ("xmark.circle", "Cross"), 292, 118),
            c("VIEW", ("rectangle.on.rectangle.circle", "View"), ("capsule.portrait", "Create"), 180, 92, ps: 150, 60),
            c("MENU", ("line.3.horizontal.circle", "Menu"), ("line.3.horizontal.circle", "Options"), 220, 92, ps: 250, 60),
        ]
    }
}

/// The controller's outline in the same 400 × 250 space
private struct PadBody: Shape {
    let family: PadFamily
    func path(in r: CGRect) -> Path {
        let sx = r.width / 400, sy = r.height / 250
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + x * sx, y: r.minY + y * sy) }
        var path = Path()
        path.move(to: p(64, 48))
        path.addQuadCurve(to: p(146, 38), control: p(98, 34))
        path.addLine(to: p(254, 38))
        path.addQuadCurve(to: p(336, 48), control: p(302, 34))
        path.addQuadCurve(to: p(386, 196), control: p(384, 82))
        path.addQuadCurve(to: p(328, 242), control: p(396, 248))
        path.addQuadCurve(to: p(272, 190), control: p(298, 238))
        path.addQuadCurve(to: p(128, 190), control: p(200, 176))
        path.addQuadCurve(to: p(72, 242), control: p(102, 238))
        path.addQuadCurve(to: p(14, 196), control: p(4, 248))
        path.addQuadCurve(to: p(64, 48), control: p(16, 82))
        path.closeSubpath()
        // Triggers
        path.addRoundedRect(in: CGRect(origin: p(70, 4), size: CGSize(width: 46 * sx, height: 22 * sy)), cornerSize: CGSize(width: 8 * sx, height: 8 * sy))
        path.addRoundedRect(in: CGRect(origin: p(284, 4), size: CGSize(width: 46 * sx, height: 22 * sy)), cornerSize: CGSize(width: 8 * sx, height: 8 * sy))
        if family == .playstation {
            // Touchpad
            path.addRoundedRect(in: CGRect(origin: p(168, 44), size: CGSize(width: 64 * sx, height: 46 * sy)), cornerSize: CGSize(width: 6 * sx, height: 6 * sy))
        }
        return path
    }
}

struct ControllerMapView: View {
    @Environment(\.dismiss) private var dismiss
    @SwiftUI.State private var family = PadFamily.connected
    @SwiftUI.State private var mode = 0
    @SwiftUI.State private var selected: String?

    private var controls: [PadControl] { PadControl.all(family) }
    private var map: [String: (action: String, key: String)] {
        var out: [String: (String, String)] = [:]
        for entry in ExfilGamepad.buttonMap(forMode: mode) {
            out[entry["id"] ?? ""] = (entry["action"] ?? "", entry["key"] ?? "")
        }
        return out
    }
    private var viewName: String { family == .playstation ? "Create" : "View" }

    var body: some View {
        ZStack {
            GS.background
            GeometryReader { geo in
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        header
                        pickers
                        let wide = geo.size.width >= 640
                        if wide {
                            calloutDiagram(width: min(geo.size.width - 40, 1000))
                        } else {
                            diagram.frame(maxWidth: 440).frame(maxWidth: .infinity)
                            selectedCard
                            list
                        }
                        footer
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 28)
                    .padding(.bottom, 40)
                    .frame(maxWidth: .infinity)
                }
            }
            closeButton
        }
    }

    // MARK: Parts

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("CONTROLLER\nMAP")
                .font(GS.din(34)).kerning(3)
                .foregroundStyle(GS.bone)
            Text(PadFamily.connectedName.map { "\($0) connected. " } ?? "" )
                .font(GS.body(16)).foregroundStyle(GS.flare.opacity(0.9))
            + Text("What every button does in Tarkov when your controller plays as mouse and keyboard. Tap a button to see it.")
                .font(GS.body(16)).foregroundStyle(GS.bone.opacity(0.75))
        }
        .padding(.trailing, 56)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var pickers: some View {
        VStack(spacing: 10) {
            segments(["Xbox", "PlayStation"], selected: family.rawValue) { family = PadFamily(rawValue: $0) ?? .xbox }
            segments(["In a raid", "Hold \(viewName)", "Inventory"], selected: mode) { mode = $0 }
            Text(modeNote)
                .font(GS.body(14)).foregroundStyle(GS.khaki)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onChange(of: mode) { _ in selected = nil }
    }

    /// Exfil's own segmented control, like the ones in Settings
    private func segments(_ titles: [String], selected: Int, pick: @escaping (Int) -> Void) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(titles.enumerated()), id: \.0) { i, title in
                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    withAnimation(.easeOut(duration: 0.15)) { pick(i) }
                } label: {
                    Text(title)
                        .font(GS.body(16))
                        .foregroundStyle(i == selected ? GS.ink : GS.bone.opacity(0.75))
                        .frame(maxWidth: .infinity, minHeight: 38)
                        .background(i == selected ? GS.khaki : Color.black.opacity(0.35))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if i < titles.count - 1 { Rectangle().fill(GS.line).frame(width: 1, height: 38) }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: GS.smallCorner, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: GS.smallCorner, style: .continuous).stroke(GS.line, lineWidth: 1))
    }

    private var modeNote: String {
        switch mode {
        case 1: return "Hold \(viewName) and press another button for a second set of keys. Tapping \(viewName) on its own opens the inventory."
        case 2: return "After you open the inventory with \(viewName). The right stick moves the cursor and the D-pad scrolls."
        default: return "Left stick walks, right stick looks."
        }
    }

    /// The drawing on its own, with tappable buttons
    private var diagram: some View {
        GeometryReader { g in
            let s = g.size.width / 400
            ZStack(alignment: .topLeading) {
                PadBody(family: family)
                    .fill(Color.white.opacity(0.04))
                PadBody(family: family)
                    .stroke(GS.khaki.opacity(0.45), lineWidth: 1.2)
                ForEach(controls.filter { $0.id != "L3" && $0.id != "R3" }) { c in
                    let big = c.id == "LS" || c.id == "RS"
                    glyphButton(c, size: max(16, (big ? 32 : 24) * s))
                        .position(x: c.anchor.x * s, y: c.anchor.y * s)
                }
            }
        }
        .aspectRatio(400 / 250, contentMode: .fit)
    }

    private func glyphButton(_ c: PadControl, size: CGFloat) -> some View {
        let isOn = selected == c.id || (selected == "L3" && c.id == "LS") || (selected == "R3" && c.id == "RS")
        let unused = (map[c.id]?.key ?? "—") == "—"
        return Button {
            withAnimation(.easeOut(duration: 0.15)) {
                if c.id == "LS" || c.id == "RS" {
                    // Tap the stick: stick, then its click
                    let click = c.id == "LS" ? "L3" : "R3"
                    selected = selected == c.id ? click : c.id
                } else {
                    selected = selected == c.id ? nil : c.id
                }
            }
            UISelectionFeedbackGenerator().selectionChanged()
        } label: {
            Image(systemName: diagramGlyph(c))
                .font(.system(size: ["UP", "DOWN", "LEFT", "RIGHT"].contains(c.id) ? size * 0.7 : size, weight: .medium))
                .foregroundStyle(isOn ? GS.flare : GS.bone.opacity(unused ? 0.3 : 0.95))
                .frame(width: size * 1.4, height: size * 1.4)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(c.name): \(describe(c.id))")
    }

    /// In the drawing the D-pad is four arrows, not four whole D-pads
    private func diagramGlyph(_ c: PadControl) -> String {
        switch c.id {
        case "UP": return "arrowtriangle.up.fill"
        case "DOWN": return "arrowtriangle.down.fill"
        case "LEFT": return "arrowtriangle.left.fill"
        case "RIGHT": return "arrowtriangle.right.fill"
        default: return c.glyph
        }
    }

    private func describe(_ id: String) -> String {
        guard let m = map[id] else { return "nothing" }
        if m.key == "—" { return "nothing" }
        return m.action.isEmpty ? m.key : "\(m.action), \(m.key)"
    }

    @ViewBuilder private var selectedCard: some View {
        if let id = selected, let c = controls.first(where: { $0.id == id }) {
            row(c, highlighted: true)
        }
    }

    /// Narrow screens: the drawing, then every control in groups
    private var list: some View {
        let groups: [(String, [String])] = [
            ("TRIGGERS AND BUMPERS", ["RT", "LT", "RB", "LB"]),
            ("FACE BUTTONS", ["A", "B", "X", "Y"]),
            ("D-PAD", ["UP", "DOWN", "LEFT", "RIGHT"]),
            ("STICKS", ["LS", "L3", "RS", "R3"]),
            ("MIDDLE", ["VIEW", "MENU"]),
        ]
        return VStack(alignment: .leading, spacing: 16) {
            ForEach(groups, id: \.0) { title, ids in
                VStack(alignment: .leading, spacing: 6) {
                    Text(title).font(GS.din(14)).kerning(2).foregroundStyle(GS.khaki)
                    ForEach(ids, id: \.self) { id in
                        if let c = controls.first(where: { $0.id == id }) {
                            row(c, highlighted: selected == id)
                                .onTapGesture { withAnimation(.easeOut(duration: 0.15)) { selected = selected == id ? nil : id } }
                        }
                    }
                }
            }
        }
    }

    private func row(_ c: PadControl, highlighted: Bool) -> some View {
        let m = map[c.id] ?? ("", "—")
        let unused = m.key == "—"
        return HStack(spacing: 12) {
            Image(systemName: c.glyph)
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(highlighted ? GS.flare : GS.bone)
                .frame(width: 34)
            VStack(alignment: .leading, spacing: 1) {
                Text(c.name.uppercased()).font(GS.din(12)).kerning(1.5).foregroundStyle(GS.khaki)
                Text(unused ? "Nothing" : (m.action.isEmpty ? m.key : m.action))
                    .font(GS.body(17)).foregroundStyle(GS.bone.opacity(unused ? 0.4 : 1))
            }
            Spacer(minLength: 8)
            if !unused && !m.action.isEmpty {
                Text(m.key)
                    .font(GS.din(13)).kerning(1)
                    .foregroundStyle(GS.khaki)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .overlay(RoundedRectangle(cornerRadius: GS.smallCorner, style: .continuous).stroke(GS.khaki.opacity(0.4), lineWidth: 0.75))
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: GS.corner, style: .continuous).fill(highlighted ? GS.flare.opacity(0.08) : GS.card))
        .overlay(RoundedRectangle(cornerRadius: GS.corner, style: .continuous).stroke(highlighted ? GS.flare.opacity(0.5) : GS.line, lineWidth: 1))
        .contentShape(Rectangle())
    }

    /// Wide screens: the drawing in the middle, labels down each side with lines to their buttons
    private func calloutDiagram(width: CGFloat) -> some View {
        let padW = min(width * 0.5, 480)
        let padH = padW * 250 / 400
        let s = padW / 400
        let colW = (width - padW) / 2 - 24
        let left = controls.filter { $0.leftSide }.sorted { $0.anchor.y < $1.anchor.y }
        let right = controls.filter { !$0.leftSide }.sorted { $0.anchor.y < $1.anchor.y }
        let rowH: CGFloat = 46
        let height = max(padH + 40, CGFloat(max(left.count, right.count)) * rowH)
        let padOrigin = CGPoint(x: (width - padW) / 2, y: (height - padH) / 2)
        func anchor(_ c: PadControl) -> CGPoint { CGPoint(x: padOrigin.x + c.anchor.x * s, y: padOrigin.y + c.anchor.y * s) }
        func labelY(_ i: Int, _ n: Int) -> CGFloat { (height - CGFloat(n) * rowH) / 2 + (CGFloat(i) + 0.5) * rowH }

        return ZStack(alignment: .topLeading) {
            Canvas { ctx, _ in
                for (i, c) in left.enumerated() {
                    var p = Path()
                    let y = labelY(i, left.count)
                    p.move(to: CGPoint(x: colW + 6, y: y))
                    p.addLine(to: CGPoint(x: colW + 18, y: y))
                    p.addLine(to: anchor(c))
                    ctx.stroke(p, with: .color((selected == c.id ? GS.flare : GS.khaki).opacity(selected == c.id ? 0.9 : 0.3)), lineWidth: 1)
                }
                for (i, c) in right.enumerated() {
                    var p = Path()
                    let y = labelY(i, right.count)
                    p.move(to: CGPoint(x: width - colW - 6, y: y))
                    p.addLine(to: CGPoint(x: width - colW - 18, y: y))
                    p.addLine(to: anchor(c))
                    ctx.stroke(p, with: .color((selected == c.id ? GS.flare : GS.khaki).opacity(selected == c.id ? 0.9 : 0.3)), lineWidth: 1)
                }
            }
            diagram
                .frame(width: padW, height: padH)
                .offset(x: padOrigin.x, y: padOrigin.y)
            ForEach(Array(left.enumerated()), id: \.1.id) { i, c in
                callout(c, alignRight: true)
                    .frame(width: colW, height: rowH, alignment: .trailing)
                    .position(x: colW / 2, y: labelY(i, left.count))
            }
            ForEach(Array(right.enumerated()), id: \.1.id) { i, c in
                callout(c, alignRight: false)
                    .frame(width: colW, height: rowH, alignment: .leading)
                    .position(x: width - colW / 2, y: labelY(i, right.count))
            }
        }
        .frame(width: width, height: height)
        .frame(maxWidth: .infinity)
    }

    private func callout(_ c: PadControl, alignRight: Bool) -> some View {
        let m = map[c.id] ?? ("", "—")
        let unused = m.key == "—"
        let on = selected == c.id
        let tag = (!unused && !m.action.isEmpty) ? "\(c.name.uppercased())  ·  \(m.key)" : c.name.uppercased()
        return VStack(alignment: alignRight ? .trailing : .leading, spacing: 0) {
            Text(tag).font(GS.din(11)).kerning(1.2).foregroundStyle(on ? GS.flare : GS.khaki)
                .lineLimit(1).minimumScaleFactor(0.7)
            Text(unused ? "Nothing" : (m.action.isEmpty ? m.key : m.action))
                .font(GS.body(16)).foregroundStyle(GS.bone.opacity(unused ? 0.4 : 1)).lineLimit(1).minimumScaleFactor(0.7)
        }
        .multilineTextAlignment(alignRight ? .trailing : .leading)
        .contentShape(Rectangle())
        .onTapGesture { withAnimation(.easeOut(duration: 0.15)) { selected = on ? nil : c.id } }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Change any button in Settings → Remap controller buttons, and this map follows.")
            Text("Every button sends one key or click when you press it. Exfil never presses anything on its own.")
        }
        .font(GS.body(14)).foregroundStyle(GS.bone.opacity(0.6))
        .fixedSize(horizontal: false, vertical: true)
    }

    private var closeButton: some View {
        VStack {
            HStack {
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(GS.bone)
                        .frame(width: 40, height: 40)
                        .background(RoundedRectangle(cornerRadius: GS.corner, style: .continuous).fill(Color.black.opacity(0.45)))
                        .overlay(RoundedRectangle(cornerRadius: GS.corner, style: .continuous).stroke(GS.line, lineWidth: 1))
                }
                .accessibilityLabel("Close")
            }
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
    }
}
