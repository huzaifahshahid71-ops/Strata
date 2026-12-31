import SwiftUI

/// The app whose VPN lets Strata reach this iPhone's own services: LocalDevVPN, which is no longer in the App Store, or
/// WireGuard, for which Strata itself is the other end (StrataLoopback).
enum StrataVPN: String, CaseIterable {
    case wireGuard = "WireGuard", localDevVPN = "LocalDevVPN"
    static let wireGuardStore = URL(string: "https://apps.apple.com/app/wireguard/id1441195209")!
    static let localDevLink = URL(string: "localdevvpn://")!
    /// Also read by StrataLoopback in the JIT helper.
    private static let key = StrataLoopback.choiceKey

    /// Until something was chosen, it is the one that is installed.
    @MainActor static var current: StrataVPN {
        if let chosen = LCUtils.appGroupUserDefault.string(forKey: key).flatMap(StrataVPN.init) { return chosen }
        return localDevInstalled ? .localDevVPN : .wireGuard
    }
    /// Has WireGuard been set up? Asked from everywhere, so it only looks at the setting.
    static var usesWireGuard: Bool { LCUtils.appGroupUserDefault.string(forKey: key) == wireGuard.rawValue }
    static var usesLocalDevVPN: Bool { LCUtils.appGroupUserDefault.string(forKey: key) == localDevVPN.rawValue }
    static var name: String { LCUtils.appGroupUserDefault.string(forKey: key) ?? "the VPN" }
    static var nameAtStart: String { LCUtils.appGroupUserDefault.string(forKey: key) != nil ? name : "The VPN" }
    @MainActor static var localDevInstalled: Bool { UIApplication.shared.canOpenURL(localDevLink) }

    @MainActor static func choose(_ value: StrataVPN) {
        let defaults = LCUtils.appGroupUserDefault
        defaults.set(value.rawValue, forKey: key)
        if value == .wireGuard {
            // The tunnel only covers 10.7.0.x.
            if let address = defaults.string(forKey: "StrataJITDeviceAddress"), !address.hasPrefix("10.7.0.") { defaults.removeObject(forKey: "StrataJITDeviceAddress") }
            _ = StrataLoopbackKeys.loadOrMake(defaults)
            StrataLoopback.shared.start(defaults)
        } else { StrataLoopback.shared.stop() }
        StrataAutoRefresh.shared.objectWillChange.send()
    }
    /// Someone who has LocalDevVPN goes on using it, also in the texts.
    @MainActor static func start() {
        if LCUtils.appGroupUserDefault.string(forKey: key) == nil, localDevInstalled { LCUtils.appGroupUserDefault.set(localDevVPN.rawValue, forKey: key) }
        ready()
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { _ in ready() }
        // An installation goes on for a moment behind the Home Screen. After that Strata is asleep and must not keep the
        // port, or the JIT helper couldn't use it.
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            guard StrataLoopback.shared.running else { return }
            MainActor.assumeIsolated {
                sleepTask = UIApplication.shared.beginBackgroundTask(withName: "Strata WireGuard") {
                    if UIApplication.shared.applicationState == .background { StrataLoopback.shared.stop() }
                    UIApplication.shared.endBackgroundTask(sleepTask)
                }
            }
        }
    }
    @MainActor private static var sleepTask = UIBackgroundTaskIdentifier.invalid
    /// Before anything that needs the tunnel. Costs nothing when it already runs or isn't used.
    static func ready() { StrataLoopback.shared.start(LCUtils.appGroupUserDefault) }

    // MARK: Turning WireGuard on

    /// WireGuard has no link that turns it on, but iOS has a Shortcuts action that does. A Shortcut with only that action
    /// is all Strata needs; it comes back here by itself.
    static let switchName = "Strata VPN"
    private static let switchKey = "StrataWireGuardSwitchWorks", linkHost = "strata-vpn"
    /// The Shortcut has worked before.
    static var canTurnOnWireGuard: Bool { LCUtils.appGroupUserDefault.bool(forKey: switchKey) }
    @MainActor @discardableResult static func turnOnWireGuard() async -> Bool {
        let back = (LCUtils.appUrlScheme() ?? "livecontainer") + "://" + linkHost
        var link = URLComponents(string: "shortcuts://x-callback-url/run-shortcut")!
        link.queryItems = [URLQueryItem(name: "name", value: switchName), URLQueryItem(name: "x-success", value: back + "?result=on"),
                           URLQueryItem(name: "x-cancel", value: back + "?result=cancelled"), URLQueryItem(name: "x-error", value: back + "?result=failed")]
        return await UIApplication.shared.open(link.url!)
    }
    /// Shortcuts opened Strata again. Returns false for any other link.
    @MainActor static func returned(with url: URL) -> Bool {
        guard url.host?.lowercased() == linkHost else { return false }
        switch URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "result" })?.value {
        case "on": LCUtils.appGroupUserDefault.set(true, forKey: switchKey); switchFailed = false
        case "failed":
            LCUtils.appGroupUserDefault.removeObject(forKey: switchKey); switchFailed = true
            StrataAutoRefresh.shared.vpnSwitchFailed()
        default: break
        }
        NotificationCenter.default.post(name: switchChanged, object: nil)
        return true
    }
    @MainActor private(set) static var switchFailed = false
    static let switchChanged = Notification.Name("StrataVPNSwitchChanged")

    /// The file that adds the tunnel to WireGuard, which names it after the file.
    static func configurationFile() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("WireGuard", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("Strata.conf")
        try Data(StrataLoopbackKeys.loadOrMake(LCUtils.appGroupUserDefault).configuration.utf8).write(to: file, options: .atomic)
        return file
    }
}

/// Connects the VPN app once: get it, add Strata's tunnel, switch it on.
struct StrataVPNSetupView: View {
    @Environment(\.openURL) private var openURL
    @State private var vpn = StrataVPN.wireGuard
    @State private var file: URL?
    @State private var sharing = false
    @State private var localDevInstalled = false
    @State private var state = Connection.checking
    @State private var canTurnOn = false
    @State private var switchFailed = false
    private enum Connection { case checking, off, otherTunnel, noAnswer, on }
    var body: some View {
        Form {
            Section {
                Picker("VPN app", selection: $vpn) { ForEach(StrataVPN.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented).accessibilityIdentifier("vpn.app")
                Label { Text(message) } icon: {
                    if state == .checking { ProgressView() }
                    else { Image(systemName: state == .on ? "checkmark.circle.fill" : "circle.dashed").foregroundStyle(state == .on ? Color.green : Color.orange) }
                }.accessibilityIdentifier("vpn.state")
            } footer: {
                Text("iOS only lets Strata refresh itself, install apps and turn on JIT through a VPN that stays on this iPhone. Nothing goes to a server.")
            }
            if vpn == .wireGuard { wireGuard } else { localDev }
        }
        .navigationTitle("VPN").navigationBarTitleDisplayMode(.inline)
        .onReceive(NotificationCenter.default.publisher(for: StrataVPN.switchChanged)) { _ in canTurnOn = StrataVPN.canTurnOnWireGuard; switchFailed = StrataVPN.switchFailed }
        .onChange(of: vpn) { value in if value != StrataVPN.current { state = .checking }; StrataVPN.choose(value); makeFile() }
        .task {
            localDevInstalled = StrataVPN.localDevInstalled
            vpn = StrataVPN.current; canTurnOn = StrataVPN.canTurnOnWireGuard
            StrataVPN.choose(vpn); makeFile()
            while !Task.isCancelled { await check(); try? await Task.sleep(nanoseconds: 1_500_000_000) }
        }
    }
    @ViewBuilder private var wireGuard: some View {
        Section {
            Link(destination: StrataVPN.wireGuardStore) { Label("Get WireGuard from the App Store", systemImage: "arrow.down.app") }.accessibilityIdentifier("vpn.store")
        } header: { Text("1. Get WireGuard") } footer: { Text("It's free.") }
        Section {
            if let file {
                if #available(iOS 16, *) { ShareLink(item: file) { addLabel }.accessibilityIdentifier("vpn.add") }
                else { Button { sharing = true } label: { addLabel }.sheet(isPresented: $sharing) { StrataShareSheet(items: [file]) } }
            }
        } header: { Text("2. Add Strata's tunnel") } footer: {
            Text("Choose WireGuard in the share sheet (under More if it isn't shown), then allow it to add a VPN. No WireGuard there? Choose Save to Files, then in WireGuard tap + › Create from file or archive.")
        }
        Section {
            Text("In WireGuard, turn on “Strata” and come back. The circle above turns green.")
        } header: { Text("3. Turn it on") } footer: {
            Text("You can leave it on: only Strata's own connection goes through it, the internet doesn't.\n\nDeleted and reinstalled Strata? Remove the old tunnel in WireGuard and add it again.")
        }
        Section {
            if canTurnOn { Label { Text("Strata can turn WireGuard on") } icon: { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.green) } }
            else {
                Text("In Shortcuts, tap +\(StrataVPNAutomationGuide.builtIn ? ", then Edit," : "") and add the action “Set VPN”. Choose Connect and “Strata”. Name the Shortcut exactly “\(StrataVPN.switchName)”.")
                Button { UIPasteboard.general.string = StrataVPN.switchName } label: { Label("Copy the name", systemImage: "doc.on.doc") }
                Link(destination: URL(string: "shortcuts://create-shortcut")!) { Label("Open Shortcuts", systemImage: "arrow.up.forward.app") }
            }
            Button { Task { await StrataVPN.turnOnWireGuard() } } label: { Label(canTurnOn ? "Turn on WireGuard" : "Try it", systemImage: "power") }.accessibilityIdentifier("vpn.turnOn")
            if switchFailed { Text("That didn't work. Check that the Shortcut is named exactly “\(StrataVPN.switchName)” and that “Strata” is chosen in it.").font(.footnote).foregroundStyle(.orange).accessibilityIdentifier("vpn.failed") }
        } header: { Text("4. Let Strata turn it on") } footer: {
            Text("WireGuard can't be turned on by other apps, but a Shortcut can do it. After this, Refresh now connects WireGuard by itself.\n\nOn mobile data, iOS only accepts a refresh while mobile data is off for a moment, and WireGuard pauses then. So Strata gets everything ready and finishes on the next Wi-Fi. A hotspot from another device works too.")
        }
    }
    @ViewBuilder private var localDev: some View {
        Section {
            if localDevInstalled { Link(destination: StrataVPN.localDevLink) { Label("Open LocalDevVPN", systemImage: "arrow.up.forward.app") } }
            else { Text("LocalDevVPN isn't installed, and it's no longer in the App Store. Use WireGuard instead. If you have StosVPN, that works too: turn it on before you refresh.") }
        } footer: {
            if localDevInstalled { Text("Tap Connect there once. From then on Strata turns it on by itself. It also refreshes on mobile data, so there's no reason to change to WireGuard while you have it.") }
        }
    }
    private var addLabel: some View { Label("Add “Strata” to WireGuard", systemImage: "plus.circle") }
    private var message: String {
        switch state {
        case .checking: "Checking…"
        case .off: "\(vpn.rawValue) is off"
        case .otherTunnel: "A VPN is on, but it isn't Strata's tunnel. Turn on “Strata” in WireGuard, or add it again."
        case .noAnswer: vpn == .wireGuard ? "WireGuard is connected, but iOS doesn't answer. Connect to Wi-Fi." : "LocalDevVPN is on, but iOS doesn't answer. Connect to Wi-Fi."
        case .on: "\(vpn.rawValue) is connected"
        }
    }
    private func makeFile() { file = vpn == .wireGuard ? try? StrataVPN.configurationFile() : nil }
    private func check() async {
        let asked = vpn
        let reachable = await StrataAutoRefresh.tunnelReachable(), on = StrataAutoRefresh.vpnConnected()
        guard asked == vpn else { return }
        // WireGuard's own answer tells Strata's tunnel from another one with the same addresses, such as SideStore's.
        if reachable && (vpn == .localDevVPN || StrataLoopback.shared.connected) { state = .on }
        else if !on { state = .off }
        else if vpn == .wireGuard && !StrataLoopback.shared.connected { state = .otherTunnel }
        else { state = .noAnswer }
    }
}

private struct StrataShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: items, applicationActivities: nil) }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
