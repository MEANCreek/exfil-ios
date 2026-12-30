//
//  RemotePlayGuide.swift
//  Exfil
//
//  The setup walkthrough: from a fresh install of the iOS app to a paired PC
//  reachable anywhere (Exfil PC on the PC, Tailscale on both, add and pair).
//  People who'd rather not use Exfil PC can set up Apollo (or Sunshine) and
//  Tailscale themselves instead; the rest of the walkthrough is the same.
//  Shown on first launch, and from Settings and the Add PC prompt.
//

import SwiftUI
import UIKit
import Combine

/// Posted when the walkthrough's "Add my PC" button is tapped; the PC list shows its Add PC prompt.
let ExfilShowAddPCNotification = Notification.Name("ExfilShowAddPC")

@objc(RemotePlayGuideLauncher)
final class RemotePlayGuideLauncher: NSObject {
    @objc static let showAddPCNotificationName: String = ExfilShowAddPCNotification.rawValue
    private static let shownKey = "ExfilSetupWalkthroughShown"

    /// The full setup walkthrough: Exfil PC on the PC, Tailscale on both, add and pair.
    @objc static func makeViewController() -> UIViewController {
        let host = UIHostingController(rootView: SetupWalkthrough())
        host.modalPresentationStyle = .pageSheet
        host.overrideUserInterfaceStyle = .dark
        if let sheet = host.sheetPresentationController {
            sheet.detents = [.large()]
            sheet.prefersGrabberVisible = true
        }
        return host
    }

    /// True once, on a first launch with no PCs saved; marks the walkthrough as shown.
    @objc static func shouldShowOnFirstLaunch() -> Bool {
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: shownKey) { return false }
        defaults.set(true, forKey: shownKey)
        return true
    }
}

private enum Links {
    static let tailscaleAppStore = URL(string: "https://apps.apple.com/app/tailscale/id1470499037")!
    static let exfilPC = "https://meancreek.github.io/exfil-pc/"
    static let exfilPCShort = "meancreek.github.io/exfil-pc"
    static let apolloShort = "github.com/ClassicOldSong/Apollo"
    static let tailscaleShort = "tailscale.com/download"
}

/// The walkthrough's pages, in order
private enum GuidePage {
    case welcome, download, run, setUpPC, manual, phone, add
}

/// Whether Tailscale's VPN is up on this device: a tunnel interface with a
/// Tailscale (100.64.0.0/10) address.
enum TailscaleProbe {
    static func isConnected() -> Bool {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return false }
        defer { freeifaddrs(list) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor?.pointee {
            defer { cursor = entry.ifa_next }
            guard let addr = entry.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                  (entry.ifa_flags & UInt32(IFF_UP)) != 0 else { continue }
            let name = String(cString: entry.ifa_name)
            guard name.hasPrefix("utun") else { continue }
            let ip = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            if ip & 0xFFC0_0000 == 0x6440_0000 { return true }   // 100.64.0.0/10
        }
        return false
    }
}

struct SetupWalkthrough: View, ExfilGuideBlocks {
    @Environment(\.dismiss) private var dismiss
    @SwiftUI.State private var page = 0
    @SwiftUI.State private var manual = false   // setting up Apollo/Sunshine and Tailscale by hand, no Exfil PC
    @SwiftUI.State private var copied = false
    @SwiftUI.State private var sharing = false
    @SwiftUI.State private var tailscaleUp = TailscaleProbe.isConnected()
    private let isPad = UIDevice.current.userInterfaceIdiom == .pad
    private var device: String { isPad ? "iPad" : "iPhone" }
    private var pages: [GuidePage] {
        manual ? [.welcome, .manual, .phone, .add] : [.welcome, .download, .run, .setUpPC, .phone, .add]
    }
    private var pageCount: Int { pages.count }
    private var current: GuidePage { pages[min(page, pageCount - 1)] }
    private let ticker = Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()

    var body: some View {
        ZStack {
            GS.background
            VStack(spacing: 0) {
                topBar
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        switch current {
                        case .welcome: welcome
                        case .download: downloadPage
                        case .run: runPage
                        case .setUpPC: setUpPCPage
                        case .manual: manualPage
                        case .phone: phonePage
                        case .add: addPage
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                    .padding(.bottom, 24)
                    .frame(maxWidth: 680)
                    .frame(maxWidth: .infinity)
                }
                .id(page)   // a new page starts scrolled to the top
                .transition(.opacity)
                bottomBar
            }
        }
        .onReceive(ticker) { _ in
            let up = TailscaleProbe.isConnected()
            if up != tailscaleUp { withAnimation { tailscaleUp = up } }
        }
        .sheet(isPresented: $sharing) {
            ShareSheet(items: ["Exfil PC for my gaming PC: \(Links.exfilPC)"])
        }
    }

    // MARK: Chrome

    private var topBar: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(page == 0 ? "SETUP" : "STEP \(page) OF \(pageCount - 1)")
                    .font(GS.din(15)).kerning(2.2)
                    .foregroundStyle(GS.khaki)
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
            HStack(spacing: 4) {
                ForEach(1..<pageCount, id: \.self) { i in
                    Rectangle()
                        .fill(i <= page ? GS.khaki : GS.khaki.opacity(0.18))
                        .frame(height: 3)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, 14)
        .frame(maxWidth: 680)
    }

    private var bottomBar: some View {
        HStack(spacing: 12) {
            if page > 0 {
                Button { go(page - 1) } label: {
                    Label("BACK", systemImage: "chevron.left")
                        .font(GS.din(17)).kerning(1.2)
                        .foregroundStyle(GS.khaki)
                        .frame(height: 50)
                        .padding(.horizontal, 18)
                        .background(RoundedRectangle(cornerRadius: GS.smallCorner, style: .continuous).fill(GS.khaki.opacity(0.10)))
                        .overlay(RoundedRectangle(cornerRadius: GS.smallCorner, style: .continuous).stroke(GS.khaki.opacity(0.45), lineWidth: 0.75))
                }
                .buttonStyle(.plain)
            }
            if page < pageCount - 1 {
                Button { go(page + 1) } label: {
                    Text(nextTitle)
                        .font(GS.din(18)).kerning(1.4)
                        .foregroundStyle(GS.ink)
                        .frame(maxWidth: .infinity)
                        .frame(height: 50)
                        .background(RoundedRectangle(cornerRadius: GS.smallCorner, style: .continuous).fill(GS.khaki))
                }
                .buttonStyle(.plain)
            } else {
                Button { addPC() } label: {
                    Label("ADD MY PC", systemImage: "plus")
                        .font(GS.din(18)).kerning(1.4)
                        .foregroundStyle(GS.ink)
                        .frame(maxWidth: .infinity)
                        .frame(height: 50)
                        .background(RoundedRectangle(cornerRadius: GS.smallCorner, style: .continuous).fill(GS.khaki))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 16)
        .frame(maxWidth: 680)
        .frame(maxWidth: .infinity)
        .background(Color.black.opacity(0.35).ignoresSafeArea())
    }

    private var nextTitle: String {
        switch current {
        case .welcome: return "START"
        case .download: return "I'VE DOWNLOADED IT"
        case .run: return "IT'S OPEN"
        case .setUpPC: return "IT'S READY"
        case .manual: return "IT'S SET UP"
        case .phone: return tailscaleUp ? "NEXT" : "NEXT ANYWAY"
        case .add: return "NEXT"
        }
    }

    private func go(_ target: GuidePage, manual useManual: Bool) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        manual = useManual
        let path: [GuidePage] = useManual ? [.welcome, .manual, .phone, .add] : [.welcome, .download, .run, .setUpPC, .phone, .add]
        let index = path.firstIndex(of: target) ?? 0
        withAnimation(.easeInOut(duration: 0.2)) { page = index }
    }

    private func go(_ newPage: Int) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let target = max(0, min(pageCount - 1, newPage))
        if target == 0 { manual = false }
        withAnimation(.easeInOut(duration: 0.2)) { page = target }
    }

    private func addPC() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        dismiss()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
            NotificationCenter.default.post(name: ExfilShowAddPCNotification, object: nil)
        }
    }

    private func title(_ text: String, _ intro: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(text)
                .font(GS.din(32)).kerning(2.6)
                .foregroundStyle(GS.bone)
                .fixedSize(horizontal: false, vertical: true)
            Text(intro)
                .font(GS.body(16))
                .foregroundStyle(GS.bone.opacity(0.75))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Pages

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 22) {
            title("LET'S GET YOU\nSTREAMING",
                  "Exfil plays the games on your Windows PC on this \(device), at home or anywhere with signal. Setting it up takes about 10 minutes, once.")
            part("YOU'LL NEED", symbol: "checklist") {
                tip("A Windows 10 or 11 gaming PC, switched on, that you can sit at for the setup.")
                tip("This \(device).")
                tip("A Google, Microsoft, Apple or GitHub account, to link the two with Tailscale (free).")
            }
            part("WHAT WE'LL DO", symbol: "map") {
                step(1, "Download Exfil PC", "A small program for your PC that sets everything up there for you.")
                step(2, "Run it", "Install it, then open it.")
                step(3, "Set up the PC", "One button installs the streaming software and Tailscale.")
                step(4, "Tailscale on your \(device)", "So Exfil can reach the PC from anywhere.")
                step(5, "Add and pair your PC", "Type its address, then a 4-digit PIN.")
            }
            VStack(alignment: .leading, spacing: 14) {
                Button { go(.phone, manual: false) } label: {
                    Text("My PC is already set up →")
                        .font(GS.body(16))
                        .foregroundStyle(GS.khaki)
                        .underline()
                }
                .buttonStyle(.plain)
                Button { go(.manual, manual: true) } label: {
                    Text("I'd rather set up Apollo and Tailscale myself, without Exfil PC →")
                        .font(GS.body(16))
                        .foregroundStyle(GS.khaki)
                        .underline()
                        .multilineTextAlignment(.leading)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var downloadPage: some View {
        VStack(alignment: .leading, spacing: 22) {
            title("DOWNLOAD\nEXFIL PC",
                  "Exfil PC installs Apollo (the program that streams your games) and Tailscale (which lets your \(device) reach the PC away from home), and checks your PC is ready.")
            part("ON YOUR PC", symbol: "desktopcomputer") {
                step(1, "Get the link onto your PC",
                     "Easiest: send it to yourself, then open the message or email on your PC.") {
                    HStack(spacing: 10) {
                        pillButton("SEND TO ME", symbol: "square.and.arrow.up", filled: true) { sharing = true }
                        pillButton(copied ? "COPIED" : "COPY", symbol: copied ? "checkmark" : "doc.on.doc") {
                            UIPasteboard.general.string = Links.exfilPC
                            withAnimation { copied = true }
                        }
                    }
                }
                step(2, "Or type it in", "In the PC's browser, go to:") {
                    Text(Links.exfilPCShort)
                        .font(.system(size: 15, weight: .semibold, design: .monospaced))
                        .foregroundStyle(GS.bone)
                        .textSelection(.enabled)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: GS.smallCorner, style: .continuous).fill(Color.black.opacity(0.5)))
                        .overlay(RoundedRectangle(cornerRadius: GS.smallCorner, style: .continuous).stroke(GS.line, lineWidth: 1))
                    Text("Then click Download for Windows.")
                        .font(GS.body(15))
                        .foregroundStyle(GS.bone.opacity(0.65))
                }
                step(3, "Download ExfilPC-Setup.exe",
                     "It's saved to your Downloads folder. If the browser warns about it, choose Keep.")
            }
        }
    }

    private var runPage: some View {
        VStack(alignment: .leading, spacing: 22) {
            title("RUN IT", "Windows is cautious with new programs, so this takes a few clicks.")
            part("ON YOUR PC", symbol: "desktopcomputer") {
                step(1, "Open the installer", "Open Downloads and double-click ExfilPC-Setup.exe.")
                step(2, "Get past the blue warning",
                     "If Windows says \"Windows protected your PC\", click More info → Run anyway. Windows shows this for apps that aren't code-signed yet.")
                step(3, "Say Yes", "When Windows asks \"Do you want to allow this app to make changes?\", click Yes.")
                step(4, "Next, then Finish", "Exfil PC installs to Program Files and opens. It's in the Start menu from then on.")
            }
            part("GOOD TO KNOW", symbol: "lightbulb") {
                tip("Exfil PC keeps itself up to date.")
            }
        }
    }

    private var setUpPCPage: some View {
        VStack(alignment: .leading, spacing: 22) {
            title("SET UP\nTHE PC", "Exfil PC does the work. You just answer a few prompts.")
            part("IN EXFIL PC", symbol: "desktopcomputer") {
                step(1, "Click Set up this PC", "It downloads and installs Apollo and Tailscale. This takes a few minutes.")
                step(2, "Accept Windows' prompts",
                     "Click Yes or Install on anything Windows asks, including a display driver. Your screen may flicker for a moment.")
                step(3, "Sign in to Tailscale",
                     "Your browser opens Tailscale's sign-in page. Sign in with Google, Microsoft, Apple or GitHub. Remember which: you'll use the same one on your \(device).")
                step(4, "Fix anything it lists",
                     "If Exfil PC shows any problems, click the Fix button next to each. One makes sure the PC doesn't go to sleep while plugged in, since a sleeping PC can't stream.")
                step(5, "Wait for READY TO STREAM", "That shows at the top of Exfil PC when everything's done. Keep the window open for the next steps.")
            }
        }
    }

    private var manualPage: some View {
        VStack(alignment: .leading, spacing: 22) {
            title("SET IT UP\nYOURSELF",
                  "Exfil PC is optional. Exfil works with any PC running Apollo or Sunshine, the same streaming software Moonlight uses. Skip anything you have already.")
            part("ON YOUR PC", symbol: "desktopcomputer") {
                step(1, "Install Apollo",
                     "Download the latest Apollo installer from its GitHub releases page and run it. Set a username and password when its settings page opens.") {
                    monospaced(Links.apolloShort)
                }
                step(2, "Install Tailscale",
                     "Install Tailscale for Windows and sign in. Remember which account: you'll use the same one on your \(device).") {
                    monospaced(Links.tailscaleShort)
                }
                step(3, "Keep the PC awake",
                     "In Windows Settings → System → Power, set sleep to Never while plugged in. A sleeping PC can't stream.")
                step(4, "Find its Tailscale address",
                     "Click the Tailscale icon in the taskbar. Its address starts with 100. (like 100.82.14.7). You'll type it in Exfil in a moment.")
            }
            part("GOOD TO KNOW", symbol: "lightbulb") {
                tip("Sunshine works too, but only Apollo can resize the PC's screen to fit your \(device), so the picture fills it exactly. With Sunshine you get the PC's own resolution.")
                tip("Apollo gives full control only to the first device you pair. If you pair more, turn on their permissions in Apollo's settings page under Clients.")
                tip("Exfil PC can still be added later. It checks firewall and driver settings and shows how your stream is doing.")
            }
        }
    }

    private func monospaced(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 15, weight: .semibold, design: .monospaced))
            .foregroundStyle(GS.bone)
            .textSelection(.enabled)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: GS.smallCorner, style: .continuous).fill(Color.black.opacity(0.5)))
            .overlay(RoundedRectangle(cornerRadius: GS.smallCorner, style: .continuous).stroke(GS.line, lineWidth: 1))
    }

    private var phonePage: some View {
        VStack(alignment: .leading, spacing: 22) {
            title("TAILSCALE ON\nYOUR \(device.uppercased())",
                  "Tailscale links your \(device) and PC privately, so Exfil can reach the PC on cellular, at a friend's or on hotel Wi-Fi. It's free.")
            statusBadge
            part("ON YOUR \(device.uppercased())", symbol: isPad ? "ipad" : "iphone") {
                step(1, "Get the Tailscale app", "Install it from the App Store.") {
                    pillButton("OPEN THE APP STORE", symbol: "arrow.down.app", filled: true) {
                        UIApplication.shared.open(Links.tailscaleAppStore)
                    }
                }
                step(2, "Sign in with the same account",
                     "Open Tailscale and sign in with the account you used on the PC.")
                step(3, "Allow the VPN", "When iOS asks to add a VPN configuration, tap Allow. It only connects your own devices.")
                step(4, "Switch it on",
                     "Flip the switch at the top to Connected. Your PC should be in the list. Then come back to Exfil.")
            }
            part("GOOD TO KNOW", symbol: "lightbulb") {
                tip("Leave Tailscale on all the time. It's fine at home too.")
                tip("PC not in Tailscale's list? Make sure both are signed in to the same account.")
            }
        }
    }

    private var statusBadge: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(tailscaleUp ? GS.flare : GS.bad)
                .frame(width: 10, height: 10)
            Text(tailscaleUp ? "TAILSCALE IS CONNECTED" : "TAILSCALE ISN'T ON YET")
                .font(GS.din(16)).kerning(1.6)
                .foregroundStyle(tailscaleUp ? GS.flare : GS.bone.opacity(0.8))
            Spacer()
            if tailscaleUp { Image(systemName: "checkmark").foregroundStyle(GS.flare) }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: GS.corner, style: .continuous).fill(Color.black.opacity(0.42)))
        .overlay(RoundedRectangle(cornerRadius: GS.corner, style: .continuous).stroke((tailscaleUp ? GS.flare : GS.line).opacity(0.6), lineWidth: 1))
    }

    private var addPage: some View {
        VStack(alignment: .leading, spacing: 22) {
            title("ADD AND\nPAIR YOUR PC", manual ? "Last step. Sit at the PC for this one." : "Last step. Have Exfil PC open on the PC.")
            part("ADD IT", symbol: "plus.square") {
                step(1, "Find the PC's Tailscale address",
                     manual ? "Click the Tailscale icon in the PC's taskbar. Its address starts with 100. (like 100.82.14.7)."
                            : "In Exfil PC, look under AWAY · TAILSCALE. It starts with 100. (like 100.82.14.7).")
                step(2, "Tap Add my PC below",
                     "Type that address and tap OK. Using the 100. address means it works both at home and away.")
            }
            part("PAIR IT", symbol: "lock.open") {
                if manual {
                    step(3, "Type the PIN into Apollo",
                         "Exfil shows a 4-digit PIN. On the PC, open Apollo's settings page (https://localhost:47990), go to PIN, type it in with a name for this \(device), and click Send. You only do this once.")
                } else {
                    step(3, "Type the PIN into Exfil PC",
                         "Exfil shows a 4-digit PIN. On the PC, type it into the PAIR A PHONE box in Exfil PC and click PAIR. You only do this once.")
                }
                step(4, "Play", "Your PC appears in the list. Tap it, pick the game, and you're in.")
            }
            part("YOUR GAMES", symbol: "gamecontroller") {
                tip("Desktop streams the whole PC. Steam Big Picture, if you see it, opens Steam's full-screen library so you can start any Steam game with a controller.")
                tip(manual ? "Want a game to start straight from Exfil? Add it as an app in Apollo's settings page, or install Exfil PC and tick it under GAMES."
                           : "Want a game to start straight from Exfil? In Exfil PC, tick it under GAMES and click Save. It gets its own tile with its cover, and tapping it starts the game like pressing Play.")
                tip("Tarkov's tile opens the BSG Launcher. Press Play there yourself; Exfil doesn't touch games with anti-cheat.")
            }
            part("COMING FROM STEAM LINK?", symbol: "arrow.triangle.swap") {
                tip("Exfil does the same job, for everything on the PC, not just Steam: Epic games, the BSG Launcher, or the plain desktop. It also fits the picture to your \(device) exactly and works away from home through Tailscale.")
                tip("Disconnect Steam Link before you stream with Exfil. Two streams at once fight over the PC's screen and controls.")
            }
            part("IF IT DOESN'T CONNECT", symbol: "wrench.adjustable") {
                tip(manual ? "Check the PC is on and awake, and Apollo is running (its icon is in the taskbar)."
                           : "Check the PC is on and awake, and Exfil PC says READY TO STREAM.")
                tip("Check Tailscale is switched on on both the PC and this \(device).")
                tip("On cellular, if the stream stutters, set Settings → Connection → On cellular to Light.")
                tip("You can open this walkthrough again from Settings → Set up play away from home.")
            }
        }
    }
}

private struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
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
                .background(RoundedRectangle(cornerRadius: GS.corner, style: .continuous)
                    .fill(Color.black.opacity(0.42)))
                .overlay(RoundedRectangle(cornerRadius: GS.corner, style: .continuous)
                    .stroke(GS.line, lineWidth: 1))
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
                .background(RoundedRectangle(cornerRadius: GS.smallCorner, style: .continuous).fill(GS.khaki))
            VStack(alignment: .leading, spacing: 6) {
                Text(title.uppercased())
                    .font(GS.din(18))
                    .foregroundStyle(GS.bone)
                Text(detail)
                    .font(GS.body(16))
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
                .font(GS.body(16))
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
                .background(RoundedRectangle(cornerRadius: GS.smallCorner, style: .continuous).fill(filled ? GS.khaki : GS.khaki.opacity(0.10)))
                .overlay(RoundedRectangle(cornerRadius: GS.smallCorner, style: .continuous).stroke(GS.khaki.opacity(filled ? 0 : 0.45), lineWidth: 0.75))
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
                            .font(GS.body(16))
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
