//
//  TrackpadBackground.swift
//  Exfil
//
//  What's behind the trackpad: each theme has its own photo, with where it's
//  centred, how far it's zoomed in and how dark it is. Without a photo the
//  theme's own artwork shows. The editor at the bottom changes them.
//

import PhotosUI
import UIKit

@objc(ExfilTrackpadPhotos)
final class TrackpadPhotos: NSObject {
    /// Where a photo sits: the point of it in the middle of the pad (0...1 each way),
    /// and how far it's zoomed in past just filling the pad
    struct Framing: Equatable {
        var x: CGFloat = 0.5
        var y: CGFloat = 0.5
        var zoom: CGFloat = 1
        static let maxZoom: CGFloat = 5
    }

    private static var loaded: [Int: UIImage] = [:]
    private static var looked: Set<Int> = []
    private static var broughtOver = false
    private static var defaults: UserDefaults { .standard }
    static let allThemes: [ExfilSkin] = (0..<Utils.exfilSkinCount()).compactMap { ExfilSkin(rawValue: $0) }

    private static var folder: URL {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Exfil")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    private static func file(_ theme: ExfilSkin) -> URL { folder.appendingPathComponent("trackpad-background-\(theme.rawValue).jpg") }
    private static func framingKey(_ theme: ExfilSkin) -> String { "ExfilTrackpadFraming-\(theme.rawValue)" }
    private static func dimKey(_ theme: ExfilSkin) -> String { "ExfilTrackpadDim-\(theme.rawValue)" }

    /// There used to be one photo for every theme: each starts out with it
    private static func bringOver() {
        guard !broughtOver else { return }
        broughtOver = true
        let old = folder.appendingPathComponent("trackpad-background.jpg"), files = FileManager.default
        guard files.fileExists(atPath: old.path) else { return }
        for theme in allThemes where !files.fileExists(atPath: file(theme).path) {
            do { try files.copyItem(at: old, to: file(theme)) } catch { return }   // keep it, and try again next time
        }
        try? files.removeItem(at: old)
    }

    static func photo(_ theme: ExfilSkin) -> UIImage? {
        bringOver()
        if looked.insert(theme.rawValue).inserted, let data = try? Data(contentsOf: file(theme)) {
            loaded[theme.rawValue] = UIImage(data: data)
        }
        return loaded[theme.rawValue]
    }

    /// False if it couldn't be saved. Nil removes the photo.
    @discardableResult
    static func setPhoto(_ image: UIImage?, for theme: ExfilSkin) -> Bool {
        bringOver()
        if let image {
            // Upright, and no bigger than a zoomed-in pad can show
            let longest = max(image.size.width, image.size.height)
            guard longest > 0 else { return false }
            let k = min(1, 2400 / longest)
            let size = CGSize(width: max(1, (image.size.width * k).rounded()), height: max(1, (image.size.height * k).rounded()))
            let format = UIGraphicsImageRendererFormat.preferred()
            format.scale = 1
            let small = UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
            guard let data = small.jpegData(compressionQuality: 0.85), (try? data.write(to: file(theme), options: .atomic)) != nil else { return false }
            loaded[theme.rawValue] = small
        } else {
            try? FileManager.default.removeItem(at: file(theme))
            loaded[theme.rawValue] = nil
        }
        looked.insert(theme.rawValue)
        defaults.removeObject(forKey: framingKey(theme))
        changed()
        return true
    }

    static func framing(_ theme: ExfilSkin) -> Framing {
        guard let v = defaults.array(forKey: framingKey(theme)) as? [Double], v.count == 3 else { return Framing() }
        return Framing(x: min(max(v[0], 0), 1), y: min(max(v[1], 0), 1), zoom: min(max(v[2], 1), Framing.maxZoom))
    }
    static func setFraming(_ f: Framing, for theme: ExfilSkin) {
        defaults.set([Double(f.x), Double(f.y), Double(f.zoom)], forKey: framingKey(theme))
        changed()
    }

    /// Darkening over the photo, 0 ... 0.85
    static func dim(_ theme: ExfilSkin) -> CGFloat {
        let v = defaults.object(forKey: dimKey(theme)) ?? defaults.object(forKey: "ExfilTrackpadDim")
        return min(max((v as? NSNumber).map { CGFloat($0.doubleValue) } ?? 0.45, 0), 0.85)
    }
    static func setDim(_ v: CGFloat, for theme: ExfilSkin) {
        defaults.set(Double(v), forKey: dimKey(theme))
        changed()
    }

    /// The pad's own shape (width over height) when it was last shown on a screen this size
    /// (the Duo has two), so the editor shows what you'll get
    @objc static func padIsShown(_ size: CGSize, on screen: CGSize) {
        guard size.width > 60, size.height > 60 else { return }
        let now = Double((size.width / size.height * 100).rounded() / 100)
        var shapes = defaults.dictionary(forKey: "ExfilTrackpadShapes") as? [String: Double] ?? [:]
        guard shapes[shapeKey(screen)] != now || shapes["last"] != now else { return }
        shapes[shapeKey(screen)] = now
        shapes["last"] = now
        defaults.set(shapes, forKey: "ExfilTrackpadShapes")
    }
    static func padShape(on screen: CGSize) -> CGFloat {
        let shapes = defaults.dictionary(forKey: "ExfilTrackpadShapes") as? [String: Double] ?? [:]
        guard let v = shapes[shapeKey(screen)] ?? shapes["last"] else { return screen.height > screen.width ? 0.7 : 1.55 }
        return min(max(CGFloat(v), 0.4), 4)
    }
    private static func shapeKey(_ screen: CGSize) -> String { "\(Int(screen.width))x\(Int(screen.height))" }

    @objc static func removeAll() {
        for theme in allThemes {
            try? FileManager.default.removeItem(at: file(theme))
            defaults.removeObject(forKey: framingKey(theme))
            defaults.removeObject(forKey: dimKey(theme))
        }
        try? FileManager.default.removeItem(at: folder.appendingPathComponent("trackpad-background.jpg"))
        defaults.removeObject(forKey: "ExfilTrackpadDim")
        loaded = [:]
        changed()
    }

    private static func changed() {
        NotificationCenter.default.post(name: Notification.Name("ExfilLookChanged"), object: nil)
    }
}

/// The picture behind the trackpad, as it's drawn on the pad and in the editor
@objc(ExfilTrackpadBackdrop)
final class TrackpadBackdrop: UIView {
    /// Nil follows the look in effect
    var theme: ExfilSkin? { didSet { if theme != oldValue { rebuildArt(); reload() } } }
    var framing = TrackpadPhotos.Framing() { didSet { setNeedsLayout() } }
    @objc private(set) var hasPhoto = false
    private var art = ExfilThemeArtView(theme: nil, strength: 0.85)
    private let photo = UIImageView()
    private let shade = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        isUserInteractionEnabled = false
        photo.contentMode = .scaleToFill
        shade.backgroundColor = .black
        addSubview(art)
        addSubview(photo)
        addSubview(shade)
        reload()
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    private func rebuildArt() {
        art.removeFromSuperview()
        art = ExfilThemeArtView(theme: theme, strength: 0.85)
        insertSubview(art, at: 0)
    }

    @objc func reload() {
        let now = theme ?? Utils.exfilSkin()
        let image = TrackpadPhotos.photo(now)
        photo.image = image
        hasPhoto = image != nil
        photo.isHidden = !hasPhoto
        shade.isHidden = !hasPhoto
        art.isHidden = hasPhoto
        if !hasPhoto { art.refresh() }
        shade.alpha = TrackpadPhotos.dim(now)
        framing = TrackpadPhotos.framing(now)
    }

    func setDim(_ v: CGFloat) { shade.alpha = v }

    /// How big the photo is drawn
    func photoSize(zoom: CGFloat) -> CGSize {
        guard let size = photo.image?.size, size.width > 0, size.height > 0 else { return .zero }
        let k = max(bounds.width / size.width, bounds.height / size.height) * zoom
        return CGSize(width: size.width * k, height: size.height * k)
    }

    /// The nearest framing that leaves no gap at the pad's edges
    func settled(_ f: TrackpadPhotos.Framing) -> TrackpadPhotos.Framing {
        var f = f
        f.zoom = min(max(f.zoom, 1), TrackpadPhotos.Framing.maxZoom)
        let size = photoSize(zoom: f.zoom)
        guard size.width > 0, size.height > 0 else { return f }
        let mx = min(0.5, bounds.width / size.width / 2), my = min(0.5, bounds.height / size.height / 2)
        f.x = min(max(f.x, mx), 1 - mx)
        f.y = min(max(f.y, my), 1 - my)
        return f
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        art.frame = bounds
        shade.frame = bounds
        // The pad's shape changes (folded, dragged taller); the same spot stays in the middle
        let f = settled(framing), size = photoSize(zoom: f.zoom)
        photo.frame = CGRect(x: bounds.midX - f.x * size.width, y: bounds.midY - f.y * size.height, width: size.width, height: size.height)
    }
}

// MARK: - The editor

@objc(ExfilTrackpadBackgroundEditor)
final class TrackpadBackgroundEditor: UIViewController, PHPickerViewControllerDelegate, UIGestureRecognizerDelegate {
    private var theme = Utils.exfilHomeSkin()
    private let scroll = UIScrollView()
    private let column = UIStackView()
    private let body = UIStackView()     // the picture and its controls: side by side on a wide screen
    private var columnLimit: NSLayoutConstraint!
    private let heading = UILabel()
    private let done = UIButton(type: .system)
    private let tabs = UIStackView()
    private let preview = TrackpadBackdrop()
    private let words = UILabel()
    private let hint = UILabel()
    private let pick = UIButton(type: .system)
    private let center = UIButton(type: .system)
    private let remove = UIButton(type: .system)
    private let pair = UIStackView()     // Center and Remove
    private let dimRow = UIStackView()
    private let dimLabel = UILabel()
    private let dim = UISlider()
    private var backdrop: ExfilThemeArtView?
    private let stage = UIView()   // holds the preview in the middle, whatever its shape
    private var previewHeight: NSLayoutConstraint!
    private var previewWidth: NSLayoutConstraint!

    override func viewDidLoad() {
        super.viewDidLoad()
        heading.adjustsFontSizeToFitWidth = true
        heading.minimumScaleFactor = 0.6
        heading.accessibilityTraits = .header
        done.addTarget(self, action: #selector(doneTapped), for: .touchUpInside)
        done.setContentCompressionResistancePriority(.required, for: .horizontal)
        done.setContentHuggingPriority(.required, for: .horizontal)
        done.heightAnchor.constraint(equalToConstant: 44).isActive = true   // the same in every lettering
        let top = UIStackView(arrangedSubviews: [heading, done])
        top.alignment = .center
        top.spacing = 12

        tabs.distribution = .fillEqually
        tabs.spacing = 8
        for t in TrackpadPhotos.allThemes {
            let b = UIButton(type: .custom)
            b.tag = t.rawValue
            b.titleLabel?.font = Utils.exfilFont(ofSize: 15, skin: t)
            b.titleLabel?.adjustsFontSizeToFitWidth = true
            b.titleLabel?.minimumScaleFactor = 0.6
            b.setTitle(Utils.exfilSkinName(t).uppercased(), for: .normal)
            b.layer.cornerRadius = Utils.exfilSmallCorner()
            b.layer.cornerCurve = .continuous
            b.heightAnchor.constraint(equalToConstant: 44).isActive = true
            b.addTarget(self, action: #selector(tabTapped(_:)), for: .touchUpInside)
            tabs.addArrangedSubview(b)
        }

        preview.isUserInteractionEnabled = true
        preview.layer.cornerRadius = Utils.exfilCorner()
        preview.layer.cornerCurve = .continuous
        preview.layer.borderWidth = 1
        preview.isAccessibilityElement = true
        words.textAlignment = .center
        words.translatesAutoresizingMaskIntoConstraints = false
        preview.addSubview(words)
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:)))
        for g in [pan, pinch] as [UIGestureRecognizer] {
            g.delegate = self
            preview.addGestureRecognizer(g)
            scroll.panGestureRecognizer.require(toFail: g)
        }

        hint.textAlignment = .center
        hint.numberOfLines = 0
        hint.font = Utils.exfilBodyFont(ofSize: 14)

        pick.addTarget(self, action: #selector(pickTapped), for: .touchUpInside)
        center.addTarget(self, action: #selector(centerTapped), for: .touchUpInside)
        remove.addTarget(self, action: #selector(removeTapped), for: .touchUpInside)
        pair.addArrangedSubview(center)
        pair.addArrangedSubview(remove)
        pair.spacing = 10
        pair.distribution = .fillEqually

        dim.minimumValue = 0
        dim.maximumValue = 0.85
        dim.accessibilityLabel = "Darken the photo"
        dim.addTarget(self, action: #selector(dimChanged), for: .valueChanged)
        dim.addTarget(self, action: #selector(dimEnded), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        dimRow.axis = .vertical
        dimRow.spacing = 4
        dimRow.addArrangedSubview(dimLabel)
        dimRow.addArrangedSubview(dim)

        column.axis = .vertical
        column.spacing = 16
        let picture = UIStackView(arrangedSubviews: [stage, hint])
        picture.axis = .vertical
        picture.spacing = 10
        let controls = UIStackView(arrangedSubviews: [pick, pair, dimRow])
        controls.axis = .vertical
        controls.spacing = 16
        body.addArrangedSubview(picture)
        body.addArrangedSubview(controls)
        body.axis = .vertical
        body.spacing = 16
        for v in [top, tabs, body] as [UIView] { column.addArrangedSubview(v) }
        preview.translatesAutoresizingMaskIntoConstraints = false
        stage.addSubview(preview)
        column.translatesAutoresizingMaskIntoConstraints = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.alwaysBounceVertical = false
        view.addSubview(scroll)
        scroll.addSubview(column)
        previewHeight = preview.heightAnchor.constraint(equalToConstant: 200)
        columnLimit = column.widthAnchor.constraint(lessThanOrEqualToConstant: 560)
        previewWidth = preview.widthAnchor.constraint(equalToConstant: 300)
        let wide = column.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -36)
        wide.priority = .defaultHigh
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: safe.topAnchor), scroll.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: safe.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            column.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
            column.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -20),
            column.centerXAnchor.constraint(equalTo: scroll.frameLayoutGuide.centerXAnchor),
            scroll.contentLayoutGuide.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
            wide, columnLimit,
            previewHeight, previewWidth, preview.centerXAnchor.constraint(equalTo: stage.centerXAnchor),
            preview.topAnchor.constraint(equalTo: stage.topAnchor), preview.bottomAnchor.constraint(equalTo: stage.bottomAnchor),
            words.centerXAnchor.constraint(equalTo: preview.centerXAnchor), words.centerYAnchor.constraint(equalTo: preview.centerYAnchor),
        ])
        show()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        backdrop?.frame = view.bounds
        let wide = view.bounds.width > view.bounds.height
        if (body.axis == .horizontal) != wide {
            body.axis = wide ? .horizontal : .vertical
            body.alignment = wide ? .center : .fill
            body.distribution = wide ? .fillEqually : .fill
            body.spacing = wide ? 24 : 16
            columnLimit.constant = wide ? 860 : 560
            view.layoutIfNeeded()
        }
        // The pad's shape, and never so tall that the buttons are out of reach
        let room = stage.bounds.width, shape = TrackpadPhotos.padShape(on: view.window?.bounds.size ?? view.bounds.size)
        guard room > 0 else { return }
        // Under each other where the widest lettering wouldn't fit side by side
        let across: NSLayoutConstraint.Axis = room < 310 ? .vertical : .horizontal
        if pair.axis != across { pair.axis = across }
        let most = wide ? scroll.bounds.height - 190 : view.bounds.height * 0.44
        let height = min(room / shape, max(150, most)).rounded(), width = min(room, height * shape).rounded()
        if previewHeight.constant != height { previewHeight.constant = height }
        if previewWidth.constant != width { previewWidth.constant = width }
    }

    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    private func style(_ b: UIButton, _ title: String, _ symbol: String?, filled: Bool = false, color: UIColor? = nil) {
        let accent: UIColor = color ?? Utils.exfilKhaki()
        var c = UIButton.Configuration.filled()
        c.baseBackgroundColor = filled ? accent : accent.withAlphaComponent(0.14)
        c.baseForegroundColor = filled ? Utils.exfilInk() : accent
        c.background.cornerRadius = Utils.exfilSmallCorner()
        c.cornerStyle = .fixed
        c.background.strokeColor = accent.withAlphaComponent(0.35)
        c.background.strokeWidth = filled ? 0 : 0.75
        c.contentInsets = NSDirectionalEdgeInsets(top: 11, leading: 14, bottom: 11, trailing: 14)
        c.imagePadding = 8
        if let symbol { c.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)) }
        var text = AttributeContainer()
        text.font = Utils.exfilFont(ofSize: 17, skin: theme)
        text.kern = 1
        c.attributedTitle = AttributedString(title, attributes: text)
        c.titleLineBreakMode = .byTruncatingTail
        b.configuration = c
    }

    /// Everything for the theme that's picked
    private func show() {
        let accent: UIColor = Utils.exfilAccent(for: theme), name = Utils.exfilSkinName(theme).uppercased()
        view.backgroundColor = Utils.exfilSurface(for: theme)
        backdrop?.removeFromSuperview()
        let art = ExfilThemeArtView(theme: theme, strength: 0.3)
        art.frame = view.bounds
        view.insertSubview(art, at: 0)
        backdrop = art

        for case let b as UIButton in tabs.arrangedSubviews {
            let t = ExfilSkin(rawValue: b.tag) ?? .tactical, on = t == theme, its: UIColor = Utils.exfilAccent(for: t)
            b.backgroundColor = on ? its.withAlphaComponent(0.2) : UIColor(white: 1, alpha: 0.05)
            b.setTitleColor(on ? its : Utils.exfilText(for: t).withAlphaComponent(0.7), for: .normal)
            b.layer.borderWidth = on ? 1.5 : 0.75
            b.layer.borderColor = (on ? its : Utils.exfilHairline()).cgColor
            b.accessibilityTraits = on ? [.button, .selected] : .button
        }

        // The whole page wears the theme you're looking at
        let text: UIColor = Utils.exfilText(for: theme)
        heading.attributedText = NSAttributedString(string: "TRACKPAD BACKGROUND", attributes: [
            .font: Utils.exfilFont(ofSize: 24, skin: theme), .kern: 1.5, .foregroundColor: text])
        style(done, "DONE", nil, filled: true, color: accent)
        hint.textColor = text.withAlphaComponent(0.65)
        dimLabel.font = Utils.exfilFont(ofSize: 17, skin: theme)
        dimLabel.textColor = text
        dim.thumbTintColor = text

        preview.theme = theme
        preview.reload()
        preview.layer.borderColor = accent.withAlphaComponent(0.45).cgColor
        let has = preview.hasPhoto
        words.isHidden = !Utils.exfilTrackpadLabels()
        words.attributedText = NSAttributedString(string: "TRACKPAD", attributes: [
            .font: Utils.exfilFont(ofSize: 15, skin: theme), .kern: 3, .foregroundColor: accent.withAlphaComponent(has ? 0.75 : 0.45)])
        preview.accessibilityLabel = has ? "Your photo for \(name)" : "\(name) artwork"
        hint.text = has ? "Drag to move the photo · pinch to zoom" : "\(name) uses its own artwork until you choose a photo"
        style(pick, has ? "CHANGE PHOTO" : "CHOOSE A PHOTO", "photo", filled: !has, color: accent)
        style(center, "CENTER", "scope", color: accent)
        style(remove, "REMOVE", "trash", color: UIColor(red: 0.95, green: 0.45, blue: 0.4, alpha: 1))
        center.superview?.isHidden = !has
        dimRow.isHidden = !has
        dim.minimumTrackTintColor = accent
        dim.value = Float(TrackpadPhotos.dim(theme))
        showDim()
    }

    private func showDim() {
        dimLabel.text = "DARKEN · \(Int((dim.value * 100).rounded()))%"
        dim.accessibilityValue = "\(Int((dim.value * 100).rounded())) percent"
    }

    @objc private func doneTapped() {
        Utils.exfilImpact(.light)
        dismiss(animated: true)
    }

    @objc private func tabTapped(_ b: UIButton) {
        // Not while a change to this one is still under a finger: it would be saved to the other
        guard let t = ExfilSkin(rawValue: b.tag), t != theme, !dim.isTracking,
              !(preview.gestureRecognizers ?? []).contains(where: { $0.state == .began || $0.state == .changed }) else { return }
        Utils.exfilSelectionTick()
        theme = t
        UIView.transition(with: view, duration: 0.22, options: [.transitionCrossDissolve, .allowUserInteraction]) { self.show() }
    }

    // MARK: Framing

    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool { preview.hasPhoto }
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        g.view === preview && other.view === preview
    }

    @objc private func panned(_ g: UIPanGestureRecognizer) {
        if g.state == .changed {
            let t = g.translation(in: preview), size = preview.photoSize(zoom: preview.framing.zoom)
            g.setTranslation(.zero, in: preview)
            guard size.width > 0, size.height > 0 else { return }
            var f = preview.settled(preview.framing)
            f.x -= t.x / size.width
            f.y -= t.y / size.height
            preview.framing = preview.settled(f)
        }
        finish(g)
    }

    @objc private func pinched(_ g: UIPinchGestureRecognizer) {
        if g.state == .changed {
            var f = preview.framing
            f.zoom *= g.scale
            g.scale = 1
            preview.framing = preview.settled(f)
        }
        finish(g)
    }

    private func finish(_ g: UIGestureRecognizer) {
        if g.state == .ended || g.state == .cancelled { TrackpadPhotos.setFraming(preview.framing, for: theme) }
    }

    @objc private func centerTapped() {
        Utils.exfilImpact(.light)
        preview.framing = TrackpadPhotos.Framing()
        UIView.animate(withDuration: 0.35, delay: 0, usingSpringWithDamping: 0.85, initialSpringVelocity: 0) { self.preview.layoutIfNeeded() }
        TrackpadPhotos.setFraming(preview.framing, for: theme)
    }

    @objc private func dimChanged() {
        preview.setDim(CGFloat(dim.value))
        showDim()
    }
    @objc private func dimEnded() { TrackpadPhotos.setDim(CGFloat((dim.value * 100).rounded() / 100), for: theme) }

    @objc private func removeTapped() {
        Utils.exfilImpact(.light)
        TrackpadPhotos.setPhoto(nil, for: theme)
        show()
    }

    // MARK: Choosing

    @objc private func pickTapped() {
        Utils.exfilImpact(.light)
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = 1
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        present(picker, animated: true)
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard let item = results.first?.itemProvider else { return }
        let chosenFor = theme
        guard item.canLoadObject(ofClass: UIImage.self) else { return failed() }
        hint.text = "Getting the photo…"
        item.loadObject(ofClass: UIImage.self) { object, _ in
            DispatchQueue.main.async {
                guard let image = object as? UIImage, TrackpadPhotos.setPhoto(image, for: chosenFor) else { return self.failed() }
                self.show()
            }
        }
    }

    private func failed() {
        show()
        hint.text = "That photo couldn't be used. Try another one."
    }
}
