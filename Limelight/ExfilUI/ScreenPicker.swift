//
//  ScreenPicker.swift
//  Exfil
//
//  The PC screens panel: a card for each screen that's plugged into the PC, with
//  a small live picture of it. Exfil PC supplies both (see ExfilPC/screens.go);
//  without it there are only numbers to pick from.
//

import UIKit

@objc(ExfilScreenPicker)
final class ExfilScreenPicker: UIView {
    /// The screen's number for Apollo's shortcut, its id (nil when Exfil PC didn't answer) and its name
    @objc var onPick: ((Int, String?, String) -> Void)?
    @objc var onMoveWindow: (() -> Void)?

    private struct Screen: Equatable {
        var id: String?
        var number: Int
        var title: String
        var detail: String
    }

    private let panel = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterialDark))
    private let cards = UIStackView()
    private let note = UILabel()
    private var screens: [Screen] = []
    private var pictures: [String: UIImage] = [:]
    private var cardViews: [ScreenCard] = []
    private var shown: (id: String?, number: Int) = (nil, 0)
    private var unlisted = 2   // how many numbers to offer without a list

    @objc init(shownID: String?, number: Int) {
        shown = (shownID, number)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        buildPanel()
        say("Asking your PC…")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) isn't used") }

    // MARK: What the PC answered

    /// `list` is /exfil/screens' "screens"
    @objc func showScreens(_ list: [[String: Any]]) {
        let new = list.compactMap { s -> Screen? in
            guard let id = s["id"] as? String, let number = s["number"] as? Int else { return nil }
            let virtual = s["virtual"] as? Bool ?? false
            let name = s["name"] as? String ?? ""
            var detail = "\(s["width"] as? Int ?? 0) × \(s["height"] as? Int ?? 0)"
            if s["primary"] as? Bool ?? false { detail += " · Main" }
            return Screen(id: id, number: number,
                          title: virtual ? "Virtual screen" : name.isEmpty ? "Screen \(number)" : name, detail: detail)
        }
        // Nothing picked yet: a stream with a screen of its own starts on that one
        if shown.id == nil, shown.number == 0,
           let own = list.first(where: { $0["virtual"] as? Bool ?? false }) {
            shown.id = own["id"] as? String
        }
        say(nil)
        if new != screens { screens = new; rebuild() }
    }

    @objc func showPicture(_ image: UIImage?, forScreen id: String) {
        pictures[id] = image
        cardViews.first { $0.screenID == id }?.setPicture(image, loading: false)
    }

    /// Exfil PC didn't answer: numbers only, as many as the person asks for
    @objc func showNumbersOnly(_ why: String) {
        say(why)
        // A hiccup doesn't take away a list that's already up
        if screens.contains(where: { $0.id != nil }) { return }
        let new = (1...unlisted).map { Screen(id: nil, number: $0, title: "Screen \($0)", detail: "") }
        if new != screens { screens = new; rebuild() }
    }

    // MARK: Building

    private func say(_ text: String?) {
        note.text = text
        note.isHidden = text == nil
    }

    private func rebuild() {
        cards.arrangedSubviews.forEach { $0.removeFromSuperview() }
        cardViews = screens.map { s in
            let card = ScreenCard(id: s.id, title: s.title, detail: s.detail,
                                  selected: s.id != nil && shown.id != nil ? s.id == shown.id : s.number == shown.number)
            if let id = s.id { card.setPicture(pictures[id], loading: pictures[id] == nil) }
            card.addAction(UIAction { [weak self] _ in self?.onPick?(s.number, s.id, s.title) }, for: .touchUpInside)
            return card
        }
        cardViews.forEach(cards.addArrangedSubview)
        if screens.first?.id == nil, unlisted < 13 {   // Apollo's shortcuts stop at F13
            let more = ScreenCard(id: nil, title: "More", detail: "", selected: false, symbol: "plus")
            more.accessibilityLabel = "More screens"
            more.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                self.unlisted += 1
                self.showNumbersOnly(self.note.text ?? "")
            }, for: .touchUpInside)
            cards.addArrangedSubview(more)
        }
    }

    private func buildPanel() {
        panel.contentView.backgroundColor = Utils.exfilSurface(withAlpha: 0.55)
        panel.layer.cornerRadius = Utils.exfilCorner()
        panel.layer.cornerCurve = .continuous
        panel.layer.borderWidth = 0.75
        panel.layer.borderColor = Utils.exfilLineColor().cgColor
        panel.clipsToBounds = true
        panel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(panel)

        let title = UILabel()
        title.attributedText = NSAttributedString(string: "PC SCREENS", attributes: [
            .font: Utils.exfilFont(ofSize: 16)!, .kern: 1.5, .foregroundColor: Utils.exfilBone()!])

        note.font = .systemFont(ofSize: 12, weight: .medium)
        note.textColor = Utils.exfilBone().withAlphaComponent(0.6)
        note.numberOfLines = 0

        cards.spacing = 10
        cards.alignment = .top
        cards.translatesAutoresizingMaskIntoConstraints = false
        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        scroll.addSubview(cards)

        var look = UIButton.Configuration.plain()
        look.image = UIImage(systemName: "macwindow.on.rectangle", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13))
        look.imagePadding = 8
        look.contentInsets = .init(top: 8, leading: 0, bottom: 8, trailing: 0)
        look.baseForegroundColor = Utils.exfilKhaki()
        look.attributedTitle = AttributedString("Move window to next screen",
                                                attributes: .init([.font: UIFont.systemFont(ofSize: 13, weight: .medium)]))
        let move = UIButton(configuration: look, primaryAction: UIAction { [weak self] _ in self?.onMoveWindow?() })
        move.contentHorizontalAlignment = .leading
        move.accessibilityHint = "Brings the window you're using onto another monitor"

        let column = UIStackView(arrangedSubviews: [title, note, scroll, move])
        column.axis = .vertical
        column.spacing = 8
        column.translatesAutoresizingMaskIntoConstraints = false
        panel.contentView.addSubview(column)

        // As wide as the cards, until there's no more room: then they scroll
        let hug = scroll.widthAnchor.constraint(equalTo: cards.widthAnchor)
        hug.priority = .defaultHigh
        let c = panel.contentView
        NSLayoutConstraint.activate([
            panel.topAnchor.constraint(equalTo: topAnchor), panel.bottomAnchor.constraint(equalTo: bottomAnchor),
            panel.leadingAnchor.constraint(equalTo: leadingAnchor), panel.trailingAnchor.constraint(equalTo: trailingAnchor),
            column.topAnchor.constraint(equalTo: c.topAnchor, constant: 12),
            column.bottomAnchor.constraint(equalTo: c.bottomAnchor, constant: -6),
            column.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 14),
            column.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -14),
            column.widthAnchor.constraint(greaterThanOrEqualToConstant: 260),
            cards.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            cards.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            cards.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            cards.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            scroll.heightAnchor.constraint(equalTo: cards.heightAnchor),
            hug,
        ])
    }
}

/// One screen: its picture, name and size
private final class ScreenCard: UIControl {
    let screenID: String?
    private let picture = UIImageView()
    private let symbol = UIImageView()
    private let spinner = UIActivityIndicatorView(style: .medium)

    init(id: String?, title: String, detail: String, selected: Bool, symbol symbolName: String = "display") {
        screenID = id
        super.init(frame: .zero)
        let box = UIView()
        box.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        box.layer.cornerRadius = Utils.exfilSmallCorner()
        box.layer.cornerCurve = .continuous
        box.layer.borderWidth = selected ? 2 : 0.75
        box.layer.borderColor = (selected ? Utils.exfilKhaki() : Utils.exfilHairline()).cgColor
        box.clipsToBounds = true
        picture.contentMode = .scaleAspectFit   // upright and ultrawide screens keep their shape
        symbol.image = UIImage(systemName: symbolName, withConfiguration: UIImage.SymbolConfiguration(pointSize: 24))
        symbol.tintColor = Utils.exfilBone().withAlphaComponent(0.4)
        symbol.contentMode = .center
        spinner.color = Utils.exfilBone()

        let name = UILabel()
        name.text = title
        name.font = .systemFont(ofSize: 13, weight: .semibold)
        name.textColor = selected ? Utils.exfilKhaki() : Utils.exfilBone()
        name.lineBreakMode = .byTruncatingTail
        let size = UILabel()
        size.text = detail
        size.font = .systemFont(ofSize: 11, weight: .medium)
        size.textColor = Utils.exfilBone().withAlphaComponent(0.6)
        size.isHidden = detail.isEmpty

        let column = UIStackView(arrangedSubviews: [box, name, size])
        column.axis = .vertical
        column.spacing = 2
        column.setCustomSpacing(6, after: box)
        column.isUserInteractionEnabled = false
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)
        for v in [symbol, picture, spinner] {
            v.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(v)
            NSLayoutConstraint.activate([
                v.topAnchor.constraint(equalTo: box.topAnchor), v.bottomAnchor.constraint(equalTo: box.bottomAnchor),
                v.leadingAnchor.constraint(equalTo: box.leadingAnchor), v.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            ])
        }
        NSLayoutConstraint.activate([
            box.widthAnchor.constraint(equalToConstant: 160), box.heightAnchor.constraint(equalToConstant: 90),
            column.topAnchor.constraint(equalTo: topAnchor), column.bottomAnchor.constraint(equalTo: bottomAnchor),
            column.leadingAnchor.constraint(equalTo: leadingAnchor), column.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        isAccessibilityElement = true
        accessibilityTraits = selected ? [.button, .selected] : .button
        accessibilityLabel = detail.isEmpty ? title : "\(title), \(detail)"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) isn't used") }

    func setPicture(_ image: UIImage?, loading: Bool) {
        picture.image = image
        symbol.isHidden = image != nil || loading
        if loading { spinner.startAnimating() } else { spinner.stopAnimating() }
    }

    override var isHighlighted: Bool { didSet { alpha = isHighlighted ? 0.6 : 1 } }
}
