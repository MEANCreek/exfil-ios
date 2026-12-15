//
//  ExfilTerms.swift
//  Exfil
//
//  The terms of use. The text is docs/TERMS.md, bundled as TERMS.md, so the app,
//  Exfil PC and the website all show the same words. Exfil asks for agreement on
//  first launch and again whenever the "Version N" line in that file goes up.
//

import SwiftUI
import UIKit

@objc(ExfilTermsLauncher)
final class ExfilTermsLauncher: NSObject {
    private static let agreedKey = "ExfilTermsAgreedVersion"

    /// The full text of TERMS.md, or nil if it's missing from the bundle
    static var text: String? {
        guard let url = Bundle.main.url(forResource: "TERMS", withExtension: "md") else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    /// The "Version N" from the terms' second line
    static var currentVersion: Int {
        guard let text = text,
              let range = text.range(of: #"Version (\d+)"#, options: .regularExpression),
              let n = Int(text[range].dropFirst("Version ".count)) else { return 1 }
        return n
    }

    /// Whether this version of the terms still needs agreeing to
    @objc static func needsAgreement() -> Bool {
        UserDefaults.standard.integer(forKey: agreedKey) < currentVersion
    }

    /// First launch or changed terms: full screen, can't be swiped away, only "I agree"
    @objc(makeAgreementViewControllerOnAgree:)
    static func makeAgreementViewController(onAgree: @escaping () -> Void) -> UIViewController {
        let ref = WeakRef()
        let host = UIHostingController(rootView: TermsView(asking: true) {
            UserDefaults.standard.set(currentVersion, forKey: agreedKey)
            ref.controller?.dismiss(animated: true) { onAgree() }
        })
        ref.controller = host
        host.modalPresentationStyle = .fullScreen
        host.isModalInPresentation = true
        host.overrideUserInterfaceStyle = .dark
        return host
    }

    /// From Settings: just to read
    @objc static func makeReadingViewController() -> UIViewController {
        let ref = WeakRef()
        let host = UIHostingController(rootView: TermsView(asking: false) {
            ref.controller?.dismiss(animated: true)
        })
        ref.controller = host
        host.modalPresentationStyle = .pageSheet
        host.overrideUserInterfaceStyle = .dark
        if let sheet = host.sheetPresentationController {
            sheet.detents = [.large()]
            sheet.prefersGrabberVisible = true
        }
        return host
    }
}

/// Lets a view's button close the controller that hosts it
private final class WeakRef {
    weak var controller: UIViewController?
}

/// One block of the Markdown file
private enum TermsBlock: Hashable {
    case title(String), heading(String), meta(String), paragraph(String), bullet(String)
}

private func parseTerms(_ text: String) -> [TermsBlock] {
    var blocks: [TermsBlock] = []
    for raw in text.components(separatedBy: .newlines) {
        let line = raw.trimmingCharacters(in: .whitespaces)
        if line.isEmpty { continue }
        if line.hasPrefix("## ") { blocks.append(.heading(String(line.dropFirst(3)))) }
        else if line.hasPrefix("# ") { blocks.append(.title(String(line.dropFirst(2)))) }
        else if line.hasPrefix("- ") { blocks.append(.bullet(String(line.dropFirst(2)))) }
        else if line.hasPrefix("Version ") { blocks.append(.meta(line)) }
        else { blocks.append(.paragraph(line)) }
    }
    return blocks
}

/// Inline Markdown; bold runs get the heading lettering, since the body font would hide them
private func inline(_ s: String) -> AttributedString {
    var out = (try? AttributedString(markdown: s)) ?? AttributedString(s)
    for run in out.runs where run.inlinePresentationIntent?.contains(.stronglyEmphasized) == true {
        out[run.range].font = GS.din(16.5)
        out[run.range].foregroundColor = GS.bone
    }
    return out
}

struct TermsView: View {
    let asking: Bool
    let done: () -> Void

    private let blocks = parseTerms(ExfilTermsLauncher.text ?? "# Exfil terms of use\n\nThe terms couldn't be loaded. Please reinstall Exfil.")

    var body: some View {
        ZStack {
            GS.background.ignoresSafeArea()
            VStack(spacing: 0) {
                if !asking {
                    HStack {
                        Spacer()
                        Button("Done", action: done)
                            .font(GS.din(17))
                            .foregroundStyle(GS.khaki)
                    }
                    .padding(.horizontal, 22)
                    .padding(.top, 18)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if asking {
                            Text("BEFORE YOU PLAY")
                                .font(GS.din(13))
                                .tracking(2)
                                .foregroundStyle(GS.khaki)
                        }
                        ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                            row(block)
                        }
                    }
                    .frame(maxWidth: 620, alignment: .leading)
                    .padding(.horizontal, 22)
                    .padding(.top, asking ? 36 : 8)
                    .padding(.bottom, 30)
                    .frame(maxWidth: .infinity)
                }
                if asking {
                    VStack(spacing: 10) {
                        Button(action: done) {
                            Text("I AGREE")
                                .font(GS.din(20))
                                .tracking(1.5)
                                .foregroundStyle(GS.ink)
                                .frame(maxWidth: .infinity, minHeight: 56)
                                .background(GS.khaki, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        }
                        Text("You can read these again any time in Settings.")
                            .font(GS.body(13))
                            .foregroundStyle(GS.bone.opacity(0.5))
                    }
                    .frame(maxWidth: 520)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 14)
                    .frame(maxWidth: .infinity)
                    .background(.ultraThinMaterial.opacity(0.6))
                    .overlay(alignment: .top) { Rectangle().fill(GS.line).frame(height: 0.75) }
                }
            }
        }
    }

    @ViewBuilder private func row(_ block: TermsBlock) -> some View {
        switch block {
        case .title(let s):
            Text(s.uppercased())
                .font(GS.din(30))
                .foregroundStyle(GS.bone)
        case .meta(let s):
            Text(s)
                .font(GS.body(13))
                .foregroundStyle(GS.bone.opacity(0.45))
                .padding(.bottom, 4)
        case .heading(let s):
            Text(s.uppercased())
                .font(GS.din(17))
                .tracking(1)
                .foregroundStyle(GS.khaki)
                .padding(.top, 14)
        case .paragraph(let s):
            Text(inline(s))
                .font(GS.body(16))
                .foregroundStyle(GS.bone.opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)
        case .bullet(let s):
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Circle().fill(GS.khaki).frame(width: 5, height: 5).offset(y: -3)
                Text(inline(s))
                    .font(GS.body(16))
                    .foregroundStyle(GS.bone.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
