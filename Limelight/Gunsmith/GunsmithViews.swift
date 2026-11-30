//
//  GunsmithViews.swift
//  Exfil
//
//  The gun builder: pick a weapon, fit parts slot by slot, and watch the
//  stats change, in the same olive / khaki look as the rest of Exfil.
//

import SwiftUI
import UIKit
import CoreMotion

// MARK: - Look

enum GS {
    static let khaki = Color(red: 0.74, green: 0.69, blue: 0.54)
    static let bone = Color(red: 0.82, green: 0.80, blue: 0.71)
    static let flare = Color(red: 0.47, green: 1.00, blue: 0.43)
    static let bad = Color(red: 0.95, green: 0.40, blue: 0.33)
    static let ink = Color(red: 0.08, green: 0.08, blue: 0.06)
    static let card = Color(white: 1, opacity: 0.05)
    static let line = khaki.opacity(0.22)

    static func din(_ size: CGFloat) -> Font { .custom("DINCondensed-Bold", size: size) }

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

    static func rubles(_ v: Int) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.groupingSeparator = " "
        return "₽ " + (f.string(from: NSNumber(value: v)) ?? "\(v)")
    }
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

struct GSIcon: View {
    let url: String?
    var size: CGFloat = 44
    var body: some View {
        AsyncImage(url: url.flatMap(URL.init(string:))) { phase in
            if let image = phase.image {
                image.resizable().scaledToFit()
            } else {
                Image(systemName: "shippingbox").foregroundStyle(GS.khaki.opacity(0.4))
            }
        }
        .frame(width: size, height: size)
        .background(RoundedRectangle(cornerRadius: GS.corner).fill(Color.black.opacity(0.35)))
        .overlay(RoundedRectangle(cornerRadius: GS.corner).stroke(GS.line, lineWidth: 0.5))
    }
}

struct GSChip: View {
    let text: String
    var color: Color = GS.bone
    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
            .foregroundStyle(color)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 2).fill(color.opacity(0.12)))
    }
}

// MARK: - Pictures: tilt, hero, zoom

/// Gently follows how the phone is held, for a little depth on the weapon picture
final class GSTilt: ObservableObject {
    @Published var x: Double = 0
    @Published var y: Double = 0
    private let motion = CMMotionManager()
    private var reference: CMAttitude?

    func start() {
        guard motion.isDeviceMotionAvailable, !motion.isDeviceMotionActive else { return }
        motion.deviceMotionUpdateInterval = 1 / 60
        motion.startDeviceMotionUpdates(to: .main) { [weak self] data, _ in
            guard let self, let attitude = data?.attitude else { return }
            if self.reference == nil { self.reference = attitude.copy() as? CMAttitude }
            if let ref = self.reference { attitude.multiply(byInverseOf: ref) }
            let clamp = { (v: Double) in max(-1, min(1, v / 0.35)) }
            // Smooth so it floats rather than jitters
            self.x = self.x * 0.85 + clamp(attitude.roll) * 0.15
            self.y = self.y * 0.85 + clamp(attitude.pitch) * 0.15
        }
    }

    func stop() {
        motion.stopDeviceMotionUpdates()
        reference = nil
    }
}

/// Something to show full screen
struct GSZoomTarget: Identifiable {
    let id = UUID()
    let title: String
    let url: String?
    let fallback: String?
}

/// The weapon at the top of the editor: the assembled factory gun when the
/// build matches a preset, otherwise the receiver, plus the installed parts
struct GunHero: View {
    let gun: GSItem
    let build: GSBuild
    let catalog: GSCatalog
    @Binding var zoom: GSZoomTarget?
    @StateObject private var tilt = GSTilt()

    var body: some View {
        let preset = build.matchingPreset(in: catalog)
        let parts = build.installed(in: catalog)
        let picture = preset?.imageLink ?? gun.largeImageLink ?? gun.imageLink
        VStack(spacing: 12) {
            Button {
                zoom = GSZoomTarget(title: preset?.name ?? gun.name,
                                    url: preset?.zoomImageLink ?? gun.zoomImageLink,
                                    fallback: picture)
            } label: {
                ZStack {
                    RadialGradient(colors: [GS.khaki.opacity(0.16), .clear], center: .center, startRadius: 10, endRadius: 260)
                    AsyncImage(url: picture.flatMap(URL.init(string:)), transaction: Transaction(animation: .easeOut(duration: 0.25))) { phase in
                        if let image = phase.image {
                            image.resizable().scaledToFit()
                                .shadow(color: .black.opacity(0.6), radius: 14, x: CGFloat(-tilt.x * 10), y: 12 + CGFloat(tilt.y * 6))
                        } else if phase.error != nil || picture == nil {
                            Image(systemName: "scope").font(.system(size: 44)).foregroundStyle(GS.khaki.opacity(0.35))
                        } else {
                            ProgressView().tint(GS.khaki)
                        }
                    }
                    .padding(.horizontal, 8)
                    .rotation3DEffect(.degrees(tilt.x * 7), axis: (x: 0, y: 1, z: 0), perspective: 0.6)
                    .rotation3DEffect(.degrees(-tilt.y * 5), axis: (x: 1, y: 0, z: 0), perspective: 0.6)
                    .offset(x: CGFloat(tilt.x * 6), y: CGFloat(tilt.y * 4))
                }
                .frame(height: 220)
                .frame(maxWidth: .infinity)
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.caption.weight(.bold)).foregroundStyle(GS.khaki.opacity(0.7))
                        .padding(8).background(RoundedRectangle(cornerRadius: GS.corner).fill(Color.black.opacity(0.35)))
                }
            }
            .buttonStyle(.plain)

            if let preset {
                GSChip(text: "FACTORY BUILD · " + preset.name.uppercased(), color: GS.khaki)
            } else if !parts.isEmpty {
                GSChip(text: "CUSTOM BUILD · RECEIVER SHOWN, PARTS BELOW", color: GS.bone.opacity(0.8))
            }

            if !parts.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                            Button {
                                zoom = GSZoomTarget(title: part.name, url: part.zoomImageLink, fallback: part.largeImageLink ?? part.iconLink)
                            } label: {
                                GSIcon(url: part.iconLink, size: 46)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 2)
                }
            }
        }
        .onAppear { tilt.start() }
        .onDisappear { tilt.stop() }
    }
}

/// Full-screen picture with pinch-to-zoom, pan and double-tap
struct GSZoomViewer: View {
    let target: GSZoomTarget
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()
            GSZoomingImage(url: target.url, fallback: target.fallback).ignoresSafeArea()
            HStack {
                Text(target.title.uppercased()).font(GS.din(20)).foregroundStyle(GS.khaki).lineLimit(1)
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.headline).foregroundStyle(GS.bone)
                        .padding(12).background(RoundedRectangle(cornerRadius: GS.corner).fill(Color.white.opacity(0.1)))
                }
            }
            .padding(.horizontal, 18).padding(.top, 8)
        }
    }
}

struct GSZoomingImage: UIViewRepresentable {
    let url: String?
    let fallback: String?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIScrollView {
        let scroll = UIScrollView()
        scroll.backgroundColor = .clear
        scroll.minimumZoomScale = 1
        scroll.maximumZoomScale = 6
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.delegate = context.coordinator
        let imageView = UIImageView()
        imageView.contentMode = .scaleAspectFit
        imageView.frame = scroll.bounds
        imageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        scroll.addSubview(imageView)
        context.coordinator.imageView = imageView
        context.coordinator.scrollView = scroll

        let spinner = UIActivityIndicatorView(style: .large)
        spinner.color = UIColor(red: 0.77, green: 0.71, blue: 0.52, alpha: 1)
        spinner.startAnimating()
        spinner.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(spinner)
        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: scroll.frameLayoutGuide.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: scroll.frameLayoutGuide.centerYAnchor),
        ])

        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleTapped(_:)))
        doubleTap.numberOfTapsRequired = 2
        scroll.addGestureRecognizer(doubleTap)

        // Show the smaller picture first, then swap in the high-resolution one
        Task { @MainActor in
            if let small = await Self.load(fallback) { imageView.image = small; spinner.stopAnimating() }
            if let big = await Self.load(url) { imageView.image = big }
            spinner.stopAnimating()
        }
        return scroll
    }

    func updateUIView(_ uiView: UIScrollView, context: Context) {}

    private static func load(_ link: String?) async -> UIImage? {
        guard let link, let url = URL(string: link),
              let (data, _) = try? await URLSession.shared.data(from: url) else { return nil }
        return UIImage(data: data)
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        weak var imageView: UIImageView?
        weak var scrollView: UIScrollView?
        func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }
        @objc func doubleTapped(_ g: UITapGestureRecognizer) {
            guard let scroll = scrollView else { return }
            if scroll.zoomScale > 1.01 {
                scroll.setZoomScale(1, animated: true)
            } else {
                let p = g.location(in: imageView)
                let size = CGSize(width: scroll.bounds.width / 3, height: scroll.bounds.height / 3)
                scroll.zoom(to: CGRect(x: p.x - size.width / 2, y: p.y - size.height / 2, width: size.width, height: size.height), animated: true)
            }
        }
    }
}

// MARK: - Entry point for Objective-C

@objc(GunsmithLauncher)
final class GunsmithLauncher: NSObject {
    @objc static func makeViewController() -> UIViewController {
        let host = UIHostingController(rootView: GunsmithHome())
        host.modalPresentationStyle = .fullScreen
        host.overrideUserInterfaceStyle = .dark
        return host
    }
}

// MARK: - Home: saved builds and the weapon list

struct GunsmithHome: View {
    @StateObject private var store = GunsmithStore.shared
    @StateObject private var builds = GunsmithBuilds.shared
    @State private var search = ""
    @State private var path = NavigationPath()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack(path: $path) {
            ZStack {
                GS.background
                content
            }
            .navigationTitle("")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                        .tint(GS.khaki)
                }
                ToolbarItem(placement: .principal) {
                    Text("GUNSMITH").font(GS.din(24)).kerning(2).foregroundStyle(GS.khaki)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { Task { await store.load(force: true) } } label: { Image(systemName: "arrow.clockwise") }
                        .tint(GS.khaki)
                        .disabled(store.state == .loading)
                }
            }
            .navigationDestination(for: GSBuild.self) { build in
                BuildEditor(build: build)
            }
        }
        .tint(GS.khaki)
        .task { await store.load() }
    }

    @ViewBuilder private var content: some View {
        if let catalog = store.catalog {
            weaponList(catalog)
        } else if case .failed(let message) = store.state {
            VStack(spacing: 14) {
                Image(systemName: "antenna.radiowaves.left.and.right.slash").font(.system(size: 34)).foregroundStyle(GS.khaki)
                Text("COULDN'T LOAD PARTS").font(GS.din(24)).foregroundStyle(GS.bone)
                Text(message).font(.footnote).foregroundStyle(GS.bone.opacity(0.6)).multilineTextAlignment(.center)
                Button("TRY AGAIN") { Task { await store.load(force: true) } }
                    .font(GS.din(19)).buttonStyle(.borderedProminent).tint(GS.khaki).foregroundStyle(GS.ink)
            }
            .padding(32)
        } else {
            VStack(spacing: 12) {
                ProgressView().tint(GS.khaki)
                Text("LOADING EVERY WEAPON AND PART…").font(GS.din(18)).foregroundStyle(GS.bone.opacity(0.7))
                Text("From tarkov.dev. This takes a few seconds the first time.").font(.caption).foregroundStyle(GS.bone.opacity(0.45))
            }
        }
    }

    private func weaponList(_ catalog: GSCatalog) -> some View {
        let guns = catalog.guns.filter {
            search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) || ($0.caliber ?? "").localizedCaseInsensitiveContains(search)
        }
        let groups = Dictionary(grouping: guns, by: \.category).sorted { $0.key < $1.key }
        return List {
            if !builds.saved.isEmpty && search.isEmpty {
                Section {
                    ForEach(builds.saved) { build in
                        Button { path.append(build) } label: { savedRow(build, catalog) }
                            .listRowBackground(GS.card)
                    }
                    .onDelete { idx in idx.map { builds.saved[$0] }.forEach(builds.delete) }
                } header: { header("MY BUILDS") }
            }
            ForEach(groups, id: \.key) { group in
                Section {
                    ForEach(group.value) { gun in
                        Button { path.append(GSBuild.factory(gun, in: catalog)) } label: { gunRow(gun) }
                            .listRowBackground(GS.card)
                    }
                } header: { header(group.key.uppercased()) }
            }
            Section {
                Text("Weapon and part data from tarkov.dev, updated \(catalog.fetched.formatted(.relative(presentation: .named))). Exfil is a fan-made tool and is not affiliated with or endorsed by Battlestate Games. Escape from Tarkov and its game images belong to Battlestate Games.")
                    .font(.caption2).foregroundStyle(GS.bone.opacity(0.4))
                    .listRowBackground(Color.clear)
            }
        }
        .scrollContentBackground(.hidden)
        .listStyle(.plain) // flat rows, no rounded group card
        .searchable(text: $search, prompt: "Search weapons or calibers")
    }

    private func header(_ text: String) -> some View {
        Text(text).font(GS.din(17)).kerning(1).foregroundStyle(GS.khaki)
    }

    private func gunRow(_ gun: GSItem) -> some View {
        HStack(spacing: 12) {
            GSIcon(url: gun.iconLink, size: 52)
            VStack(alignment: .leading, spacing: 4) {
                Text(gun.name).font(.subheadline.weight(.semibold)).foregroundStyle(GS.bone).lineLimit(1)
                HStack(spacing: 6) {
                    if let c = gun.caliber { GSChip(text: c, color: GS.khaki) }
                    if let rpm = gun.fireRate, rpm > 0 { GSChip(text: "\(rpm) RPM") }
                }
            }
            Spacer()
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(GS.khaki.opacity(0.5))
        }
    }

    private func savedRow(_ build: GSBuild, _ catalog: GSCatalog) -> some View {
        let gun = catalog.items[build.weaponId]
        let stats = build.stats(in: catalog)
        return HStack(spacing: 12) {
            GSIcon(url: gun?.iconLink, size: 52)
            VStack(alignment: .leading, spacing: 4) {
                Text(build.name).font(.subheadline.weight(.semibold)).foregroundStyle(GS.bone).lineLimit(1)
                if let s = stats {
                    HStack(spacing: 6) {
                        GSChip(text: "ERGO \(Int(s.ergonomics.rounded()))", color: GS.khaki)
                        GSChip(text: "RECOIL \(Int(s.recoilVertical.rounded()))/\(Int(s.recoilHorizontal.rounded()))")
                    }
                }
            }
            Spacer()
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(GS.khaki.opacity(0.5))
        }
    }
}

// MARK: - Build editor

struct BuildEditor: View {
    @State var build: GSBuild
    @StateObject private var store = GunsmithStore.shared
    @StateObject private var builds = GunsmithBuilds.shared
    @State private var picking: GSNode?
    @State private var savedFlash = false
    @State private var zoom: GSZoomTarget?

    var body: some View {
        ZStack {
            GS.background
            if let catalog = store.catalog, let gun = catalog.items[build.weaponId] {
                editor(catalog, gun)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text(build.name.uppercased()).font(GS.din(20)).foregroundStyle(GS.khaki).lineLimit(1)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    builds.save(build)
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    withAnimation { savedFlash = true }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { withAnimation { savedFlash = false } }
                } label: {
                    Label(savedFlash ? "Saved" : "Save", systemImage: savedFlash ? "checkmark.circle.fill" : "square.and.arrow.down")
                }
            }
        }
        .fullScreenCover(item: $zoom) { target in
            GSZoomViewer(target: target)
        }
        .sheet(item: $picking) { node in
            if let catalog = store.catalog {
                PartPicker(node: node, build: build, catalog: catalog) { choice in
                    withAnimation(.snappy) { build.set(choice, at: node.path) }
                    UISelectionFeedbackGenerator().selectionChanged()
                    picking = nil
                }
                .presentationDetents([.large])
                .presentationBackground(Color(red: 0.07, green: 0.075, blue: 0.055))
            }
        }
    }

    private func editor(_ catalog: GSCatalog, _ gun: GSItem) -> some View {
        let stats = build.stats(in: catalog)
        let factory = GSBuild.factory(gun, in: catalog).stats(in: catalog)
        let nodes = build.nodes(in: catalog)
        return ScrollView {
            VStack(spacing: 14) {
                // Weapon
                VStack(spacing: 10) {
                    GunHero(gun: gun, build: build, catalog: catalog, zoom: $zoom)
                    TextField("Build name", text: $build.name)
                        .font(GS.din(22)).foregroundStyle(GS.bone).multilineTextAlignment(.center)
                    HStack(spacing: 6) {
                        if let c = gun.caliber { GSChip(text: c, color: GS.khaki) }
                        if let rpm = gun.fireRate, rpm > 0 { GSChip(text: "\(rpm) RPM") }
                        GSChip(text: "\(build.installed(in: catalog).count) PARTS")
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity)
                .background(RoundedRectangle(cornerRadius: GS.corner).fill(GS.card))
                .overlay(RoundedRectangle(cornerRadius: GS.corner).stroke(GS.line, lineWidth: 1))
                .overlay(GSBrackets().stroke(GS.khaki.opacity(0.7), lineWidth: 1.5))

                if let s = stats { StatsPanel(stats: s, factory: factory) }

                // Quick actions
                HStack(spacing: 10) {
                    actionButton("FACTORY", "arrow.uturn.backward") {
                        let fresh = GSBuild.factory(gun, in: catalog)
                        withAnimation(.snappy) { build.parts = fresh.parts }
                    }
                    actionButton("STRIP", "wrench.and.screwdriver") {
                        withAnimation(.snappy) { build.parts = [:] }
                    }
                }

                // Slot tree
                VStack(spacing: 0) {
                    ForEach(nodes) { node in
                        slotRow(node)
                        if node.id != nodes.last?.id { Divider().overlay(GS.line).padding(.leading, CGFloat(node.depth) * 18 + 14) }
                    }
                }
                .background(RoundedRectangle(cornerRadius: GS.corner).fill(GS.card))
                .overlay(RoundedRectangle(cornerRadius: GS.corner).stroke(GS.line, lineWidth: 1))
                .overlay(GSBrackets().stroke(GS.khaki.opacity(0.7), lineWidth: 1.5))

                Text("Stats use the game's rules: ergonomics add up, recoil modifiers add up and scale base recoil. Ammo changes recoil in game and isn't included.")
                    .font(.caption2).foregroundStyle(GS.bone.opacity(0.4)).multilineTextAlignment(.center).padding(.horizontal)
            }
            .padding(14)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
        }
    }

    private func actionButton(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).font(GS.din(18)).frame(maxWidth: .infinity).padding(.vertical, 10)
        }
        .foregroundStyle(GS.bone)
        .background(RoundedRectangle(cornerRadius: GS.corner).fill(GS.card))
        .overlay(RoundedRectangle(cornerRadius: GS.corner).stroke(GS.line, lineWidth: 0.5))
    }

    private func slotRow(_ node: GSNode) -> some View {
        HStack(spacing: 10) {
            if node.depth > 0 {
                Rectangle().fill(GS.line).frame(width: 1.5, height: 28)
                    .padding(.leading, CGFloat(node.depth - 1) * 18 + 6)
            }
            Button {
                if let item = node.item {
                    zoom = GSZoomTarget(title: item.name, url: item.zoomImageLink, fallback: item.largeImageLink ?? item.iconLink)
                } else {
                    picking = node
                }
            } label: {
                GSIcon(url: node.item?.iconLink, size: 40)
            }
            .buttonStyle(.plain)
            Button { picking = node } label: { slotRowText(node) }
                .buttonStyle(.plain)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    private func slotRowText(_ node: GSNode) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(node.slot.name.uppercased()).font(GS.din(15)).foregroundStyle(GS.khaki)
                    if node.slot.required && node.item == nil {
                        Text("REQUIRED").font(GS.din(13)).foregroundStyle(GS.bad)
                    }
                }
                Text(node.item?.name ?? "Empty")
                    .font(.subheadline).foregroundStyle(node.item == nil ? GS.bone.opacity(0.4) : GS.bone)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if let item = node.item { PartDeltas(item: item, compact: true) }
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(GS.khaki.opacity(0.5))
        }
        .contentShape(Rectangle())
    }
}

// MARK: - Stats

struct StatsPanel: View {
    let stats: GSStats
    let factory: GSStats?

    var body: some View {
        VStack(spacing: 12) {
            bar("ERGONOMICS", stats.ergonomics, factory?.ergonomics, max: 100, higherIsBetter: true, format: "%.0f")
            bar("VERTICAL RECOIL", stats.recoilVertical, factory?.recoilVertical, max: max(400, (factory?.recoilVertical ?? 0) * 1.4), higherIsBetter: false, format: "%.0f")
            bar("HORIZONTAL RECOIL", stats.recoilHorizontal, factory?.recoilHorizontal, max: max(500, (factory?.recoilHorizontal ?? 0) * 1.4), higherIsBetter: false, format: "%.0f")
            HStack(spacing: 10) {
                tile("WEIGHT", String(format: "%.2f kg", stats.weight), delta: factory.map { stats.weight - $0.weight }, unit: " kg", higherIsBetter: false)
                tile("ACCURACY", String(format: "%+.0f%%", stats.accuracy * 100), delta: nil, unit: "", higherIsBetter: false)
                tile("COST", GS.rubles(stats.price), delta: nil, unit: "", higherIsBetter: false)
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: GS.corner).fill(GS.card))
        .overlay(RoundedRectangle(cornerRadius: GS.corner).stroke(GS.line, lineWidth: 1))
                .overlay(GSBrackets().stroke(GS.khaki.opacity(0.7), lineWidth: 1.5))
    }

    private func bar(_ title: String, _ value: Double, _ base: Double?, max: Double, higherIsBetter: Bool, format: String) -> some View {
        let delta = base.map { value - $0 } ?? 0
        let good = higherIsBetter ? delta > 0.5 : delta < -0.5
        let bad = higherIsBetter ? delta < -0.5 : delta > 0.5
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(GS.din(16)).foregroundStyle(GS.khaki)
                Spacer()
                if abs(delta) > 0.5 {
                    Text(String(format: "%+.0f", delta))
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(good ? GS.flare : (bad ? GS.bad : GS.bone))
                }
                Text(String(format: format, value)).font(GS.din(22)).foregroundStyle(GS.bone).monospacedDigit()
                    .contentTransition(.numericText(value: value))
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 2).fill(Color.white.opacity(0.07))
                    RoundedRectangle(cornerRadius: 2).fill(GS.khaki)
                        .frame(width: geo.size.width * CGFloat(min(Swift.max(value / max, 0), 1)))
                    if let base {
                        Rectangle().fill(GS.bone.opacity(0.7))
                            .frame(width: 2, height: 10)
                            .offset(x: geo.size.width * CGFloat(min(Swift.max(base / max, 0), 1)) - 1)
                    }
                }
            }
            .frame(height: 6)
        }
    }

    private func tile(_ title: String, _ value: String, delta: Double?, unit: String, higherIsBetter: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(GS.din(14)).foregroundStyle(GS.khaki)
            Text(value).font(GS.din(19)).foregroundStyle(GS.bone).lineLimit(1).minimumScaleFactor(0.6)
            if let d = delta, abs(d) > 0.005 {
                Text(String(format: "%+.2f", d) + unit)
                    .font(.caption2.weight(.bold).monospacedDigit())
                    .foregroundStyle((higherIsBetter ? d > 0 : d < 0) ? GS.flare : GS.bad)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: GS.corner).fill(Color.black.opacity(0.25)))
    }
}

/// A part's own effect: ergonomics, recoil, accuracy, weight
struct PartDeltas: View {
    let item: GSItem
    var compact = false

    /// Whole numbers normally, one decimal for small or fractional values (0.5, -0.4%)
    private func signed(_ v: Double) -> String {
        let rounded = (v * 10).rounded() / 10
        return rounded == rounded.rounded() ? String(format: "%+.0f", rounded) : String(format: "%+.1f", rounded)
    }

    var body: some View {
        HStack(spacing: 4) {
            if abs(item.ergonomics) >= 0.05 {
                GSChip(text: (compact ? "" : "ERGO ") + signed(item.ergonomics),
                       color: item.ergonomics > 0 ? GS.flare : GS.bad)
            }
            if abs(item.recoilModifier) >= 0.0005 {
                GSChip(text: (compact ? "R " : "RECOIL ") + signed(item.recoilModifier * 100) + "%",
                       color: item.recoilModifier < 0 ? GS.flare : GS.bad)
            }
            if !compact && abs(item.accuracyModifier) >= 0.0005 {
                GSChip(text: "ACC " + signed(item.accuracyModifier * 100) + "%",
                       color: item.accuracyModifier < 0 ? GS.flare : GS.bad)
            }
        }
    }
}

// MARK: - Part picker

struct PartPicker: View {
    let node: GSNode
    let build: GSBuild
    let catalog: GSCatalog
    let choose: (GSItem?) -> Void

    enum Sort: String, CaseIterable { case recoil = "Recoil", ergonomics = "Ergonomics", price = "Price", name = "Name" }
    @State private var sort: Sort = .recoil
    @State private var search = ""
    @State private var zoom: GSZoomTarget?
    @Environment(\.dismiss) private var dismiss

    private var options: [GSItem] {
        let items = node.slot.allowed.compactMap { catalog.items[$0] }
            .filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
        switch sort {
        case .recoil: return items.sorted { ($0.recoilModifier, -$0.ergonomics) < ($1.recoilModifier, -$1.ergonomics) }
        case .ergonomics: return items.sorted { $0.ergonomics > $1.ergonomics }
        case .price: return items.sorted { ($0.price ?? .max) < ($1.price ?? .max) }
        case .name: return items.sorted { $0.name < $1.name }
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Sort", selection: $sort) {
                        ForEach(Sort.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                }
                Section {
                    Button { choose(nil) } label: {
                        HStack {
                            Image(systemName: "circle.slash").frame(width: 44)
                            Text(node.slot.required ? "Empty (the gun won't work without this)" : "Empty")
                            Spacer()
                            if node.item == nil { Image(systemName: "checkmark").foregroundStyle(GS.khaki) }
                        }
                        .foregroundStyle(GS.bone.opacity(0.7))
                    }
                    .listRowBackground(GS.card)
                    ForEach(options) { item in
                        let blockers = build.conflicts(for: item, replacing: node.path, in: catalog)
                        HStack(spacing: 12) {
                            Button {
                                zoom = GSZoomTarget(title: item.name, url: item.zoomImageLink, fallback: item.largeImageLink ?? item.iconLink)
                            } label: { GSIcon(url: item.iconLink, size: 48) }
                            .buttonStyle(.borderless)
                            Button { choose(item) } label: { row(item, blockers: blockers) }
                                .buttonStyle(.borderless)
                                .disabled(!blockers.isEmpty)
                        }
                        .listRowBackground(GS.card)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .listStyle(.plain)
        .listStyle(.plain) // flat rows, no rounded group card
            .fullScreenCover(item: $zoom) { target in GSZoomViewer(target: target) }
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search parts")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text(node.slot.name.uppercased()).font(GS.din(20)).foregroundStyle(GS.khaki)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .tint(GS.khaki)
    }

    private func row(_ item: GSItem, blockers: [GSItem]) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(item.name).font(.subheadline.weight(.semibold)).foregroundStyle(GS.bone).lineLimit(2)
                PartDeltas(item: item)
                HStack(spacing: 6) {
                    GSChip(text: String(format: "%.2f kg", item.weight))
                    if let p = item.price, p > 0 { GSChip(text: GS.rubles(p)) }
                    if !item.slots.isEmpty { GSChip(text: "\(item.slots.count) SLOTS", color: GS.khaki) }
                }
                if let first = blockers.first {
                    Text("Conflicts with \(first.shortName)").font(.caption2.weight(.semibold)).foregroundStyle(GS.bad)
                }
            }
            Spacer()
            if node.item?.id == item.id { Image(systemName: "checkmark").foregroundStyle(GS.khaki) }
        }
        .opacity(blockers.isEmpty ? 1 : 0.45)
    }
}
