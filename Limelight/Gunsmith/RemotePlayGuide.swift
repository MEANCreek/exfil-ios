//
//  RemotePlayGuide.swift
//  Exfil
//
//  Step-by-step instructions for setting up Tailscale on the PC and the
//  iPhone, so Exfil can reach the PC away from home (cellular, other Wi-Fi).
//  Opened from Settings → Connection and from the Add PC prompt.
//

import SwiftUI
import UIKit

/// Posted when the guide's "Add my PC" button is tapped; the PC list shows its Add PC prompt.
let ExfilShowAddPCNotification = Notification.Name("ExfilShowAddPC")

@objc(RemotePlayGuideLauncher)
final class RemotePlayGuideLauncher: NSObject {
    @objc static let showAddPCNotificationName: String = ExfilShowAddPCNotification.rawValue

    @objc static func makeViewController() -> UIViewController {
        let host = UIHostingController(rootView: RemotePlayGuide())
        host.modalPresentationStyle = .pageSheet
        host.overrideUserInterfaceStyle = .dark
        if let sheet = host.sheetPresentationController {
            sheet.detents = [.large()]
            sheet.prefersGrabberVisible = true
        }
        return host
    }
}

private enum Links {
    static let appStore = URL(string: "https://apps.apple.com/app/tailscale/id1470499037")!
    static let pcDownload = "https://tailscale.com/download/windows"
}

struct RemotePlayGuide: View, ExfilGuideBlocks {
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false
    private let isPad = UIDevice.current.userInterfaceIdiom == .pad
    private var device: String { isPad ? "iPad" : "iPhone" }

    var body: some View {
        ZStack {
            GS.background
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    header
                    part("ON YOUR PC", symbol: "desktopcomputer") {
                        step(1, "Install Tailscale",
                             "On your PC, open tailscale.com/download and install Tailscale for Windows.") {
                            pillButton(copied ? "LINK COPIED" : "COPY PC DOWNLOAD LINK",
                                       symbol: copied ? "checkmark" : "doc.on.doc") {
                                UIPasteboard.general.string = Links.pcDownload
                                withAnimation { copied = true }
                            }
                        }
                        step(2, "Sign in",
                             "Open Tailscale from the tray at the bottom-right of the taskbar (near the clock) and sign in. Pick an account you can also use on your \(device): Google, Microsoft, Apple or GitHub.")
                        step(3, "Keep it running",
                             "Click the Tailscale tray icon → Preferences and turn on \"Run unattended\", so Tailscale stays connected after a restart.")
                        step(4, "Note your PC's address",
                             "Click the tray icon again. Under \"This device\" you'll see your PC's name and an address starting with 100. You'll type one of these into Exfil.")
                    }
                    part("ON YOUR \(device.uppercased())", symbol: isPad ? "ipad" : "iphone") {
                        step(5, "Get the Tailscale app",
                             "Install Tailscale from the App Store.") {
                            pillButton("OPEN THE APP STORE", symbol: "arrow.down.app") {
                                UIApplication.shared.open(Links.appStore)
                            }
                        }
                        step(6, "Sign in with the same account",
                             "Open Tailscale and sign in with the same account you used on the PC. When iOS asks to add a VPN configuration, tap Allow.")
                        step(7, "Turn it on",
                             "Flip the switch at the top to Connected. Your PC should appear in the list with its 100. address.")
                    }
                    part("IN EXFIL", symbol: "scope") {
                        step(8, "Add your PC",
                             "Tap Add my PC and type the PC's 100. address, or its Tailscale name (for example gaming-pc).") {
                            pillButton("ADD MY PC", symbol: "plus", filled: true) {
                                dismiss()
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                                    NotificationCenter.default.post(name: ExfilShowAddPCNotification, object: nil)
                                }
                            }
                        }
                        step(9, "Pair if asked",
                             "If Exfil shows a PIN, open Apollo's web page on the PC, go to PIN and enter it. If you already paired at home, Exfil knows it's the same PC.")
                    }
                    tips
                }
                .padding(.horizontal, 20)
                .padding(.top, 28)
                .padding(.bottom, 40)
                .frame(maxWidth: 680)
                .frame(maxWidth: .infinity)
            }
            VStack {
                HStack {
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(GS.bone)
                            .frame(width: 40, height: 40)
                            .background(RoundedRectangle(cornerRadius: GS.corner).fill(Color.black.opacity(0.45)))
                            .overlay(RoundedRectangle(cornerRadius: GS.corner).stroke(GS.khaki.opacity(0.28), lineWidth: 1))
                    }
                    .accessibilityLabel("Close")
                }
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("PLAY AWAY\nFROM HOME")
                .font(GS.din(34)).kerning(3)
                .foregroundStyle(GS.bone)
                .padding(.trailing, 56)
            Text("Tailscale links your \(device) and PC privately, so Exfil can reach your PC from anywhere: on cellular, at a friend's or on hotel Wi-Fi. It's free for personal use and takes about 5 minutes.")
                .font(.subheadline)
                .foregroundStyle(GS.bone.opacity(0.75))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var tips: some View {
        part("GOOD TO KNOW", symbol: "lightbulb") {
            tip("Leave Tailscale switched on on your \(device). It's fine at home too.")
            tip("Your PC has to be on and awake, with Apollo running.")
            tip("On cellular, if the stream stutters, set Settings → Connection → On cellular to Light.")
            tip("PC shows as offline? Check that Tailscale on the PC says Connected and both devices use the same account.")
        }
    }
}

// MARK: - Building blocks shared by the guides

protocol ExfilGuideBlocks {}

extension ExfilGuideBlocks {

    func part<Content: View>(_ title: String, symbol: String,
                                     @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: symbol)
                .font(GS.din(15)).kerning(2.2)
                .foregroundStyle(GS.khaki)
            VStack(alignment: .leading, spacing: 18) { content() }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: GS.corner)
                    .fill(Color.black.opacity(0.42)))
                .overlay(RoundedRectangle(cornerRadius: GS.corner)
                    .stroke(GS.line, lineWidth: 1))
                .overlay(GSBrackets().stroke(GS.khaki.opacity(0.7), lineWidth: 1.5))
        }
    }

    func step(_ number: Int, _ title: String, _ detail: String) -> some View {
        step(number, title, detail) { EmptyView() }
    }

    func step<Extra: View>(_ number: Int, _ title: String, _ detail: String,
                                   @ViewBuilder extra: () -> Extra) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(number)")
                .font(GS.din(17))
                .foregroundStyle(GS.ink)
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 2).fill(GS.khaki))
            VStack(alignment: .leading, spacing: 6) {
                Text(title.uppercased())
                    .font(GS.din(18))
                    .foregroundStyle(GS.bone)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(GS.bone.opacity(0.72))
                    .fixedSize(horizontal: false, vertical: true)
                extra()
            }
        }
    }

    func tip(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Rectangle().fill(GS.khaki).frame(width: 5, height: 5).padding(.top, 7)
            Text(text)
                .font(.subheadline)
                .foregroundStyle(GS.bone.opacity(0.72))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    func pillButton(_ title: String, symbol: String, filled: Bool = false,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(GS.din(16)).kerning(1.2)
                .foregroundStyle(filled ? GS.ink : GS.khaki)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(RoundedRectangle(cornerRadius: 2).fill(filled ? GS.khaki : GS.khaki.opacity(0.10)))
                .overlay(RoundedRectangle(cornerRadius: 2).stroke(GS.khaki.opacity(filled ? 0 : 0.45), lineWidth: 0.75))
        }
        .buttonStyle(.plain)
        .padding(.top, 4)
    }
}

// MARK: - Mouse & keyboard tips

@objc(MouseKeyboardGuideLauncher)
final class MouseKeyboardGuideLauncher: NSObject {
    @objc static func makeViewController() -> UIViewController {
        let host = UIHostingController(rootView: MouseKeyboardGuide())
        host.modalPresentationStyle = .pageSheet
        host.overrideUserInterfaceStyle = .dark
        if let sheet = host.sheetPresentationController {
            sheet.detents = [.large()]
            sheet.prefersGrabberVisible = true
        }
        return host
    }
}

struct MouseKeyboardGuide: View, ExfilGuideBlocks {
    @Environment(\.dismiss) private var dismiss
    private let isPad = UIDevice.current.userInterfaceIdiom == .pad

    var body: some View {
        ZStack {
            GS.background
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("MOUSE &\nKEYBOARD")
                            .font(GS.din(34)).kerning(3)
                            .foregroundStyle(GS.bone)
                            .padding(.trailing, 56)
                        Text("A Bluetooth mouse and keyboard work with Exfil like they do on your PC. Pair them in Settings → Bluetooth, then start a stream.")
                            .font(.subheadline)
                            .foregroundStyle(GS.bone.opacity(0.75))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if isPad { padSection } else { phoneSection }
                    part("KEYBOARD", symbol: "keyboard") {
                        tip("A Bluetooth keyboard works straight away: every key goes to your PC, including Esc, Tab and the F keys.")
                        tip("No keyboard? The keyboard button in the stream's dock opens the on-screen one.")
                    }
                    part("GOOD TO KNOW", symbol: "lightbulb") {
                        tip("A Bluetooth controller works too: Settings → Bluetooth controller.")
                        tip("Mouse and keyboard work alongside the on-screen and portrait buttons, so mix whatever suits you.")
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 28)
                .padding(.bottom, 40)
                .frame(maxWidth: 680)
                .frame(maxWidth: .infinity)
            }
            VStack {
                HStack {
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(GS.bone)
                            .frame(width: 40, height: 40)
                            .background(RoundedRectangle(cornerRadius: GS.corner).fill(Color.black.opacity(0.45)))
                            .overlay(RoundedRectangle(cornerRadius: GS.corner).stroke(GS.khaki.opacity(0.28), lineWidth: 1))
                    }
                    .accessibilityLabel("Close")
                }
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
        }
    }

    private var padSection: some View {
        part("MOUSE ON IPAD", symbol: "computermouse") {
            tip("Your iPad's pointer is hidden over the stream and locked to the game, so moving the mouse works like on your PC, including aiming in a raid.")
            tip("While the mouse is in use, tap Exfil's own buttons (dock, portrait buttons) with your finger.")
        }
    }

    private var phoneSection: some View {
        part("MOUSE ON IPHONE", symbol: "computermouse") {
            tip("iPhone runs a mouse through AssistiveTouch, which draws its own round pointer over every app. Apps can't hide it, but you can make it fade away:")
            step(1, "Open AssistiveTouch", "On your iPhone, go to Settings → Accessibility → Touch → AssistiveTouch and turn it on. Pair the mouse under Devices if it isn't already.")
            step(2, "Auto-hide the pointer", "Tap Pointer Style, turn on Auto-Hide and set it to 1 or 2 seconds. The pointer disappears as soon as you stop moving the mouse.")
            step(3, "Make it small and dim", "In Pointer Style, drag Size to the smallest and pick a dark colour, so it's barely there while you move.")
            step(4, "Hide the menu button", "Back in AssistiveTouch, set Idle Opacity to the lowest so its floating button stays out of the way.")
        }
    }
}
