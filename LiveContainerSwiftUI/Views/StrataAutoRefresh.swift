import SwiftUI
import BackgroundTasks
import Network
import UserNotifications

/// Refreshes Strata without being asked: when it opens, when the VPN connects while it is open, and in the
/// background when iOS allows it. It only asks for something when it can't do it alone.
@MainActor final class StrataAutoRefresh: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    static let shared = StrataAutoRefresh()
    /// Both are listed in Info.plist (BGTaskSchedulerPermittedIdentifiers).
    static let appRefreshIdentifier = "com.strata.refresh"
    static let processingIdentifier = "com.strata.refresh.processing"
    private static let oldIdentifier = "com.strata.sidestore.refresh"
    private static let expiryNotice = "com.strata.refresh.expiry"   // r71-r74
    private static let noticePrefix = "com.strata.refresh.notice."
    private let defaults = LCUtils.appGroupUserDefault
    @Published var showReminder = false
    @Published private(set) var reminderMessage = ""
    private var lastPrompt: Date?
    var installedExpiry: Date? { StrataRefreshExpiry.installedExpiry() }
    @Published private(set) var busy = false
    @Published private(set) var status: String
    private var token: UUID?
    private var watchdog: Task<Void, Never>?
    private var operation: Task<Void, Never>?
    private var checking = false
    var nativeReady: Bool { StrataNativeRefreshBridge.isReady() || (StrataAppleAccount.shared.signedIn && FileManager.default.fileExists(atPath: LiveBoardBuiltInJIT.pairingURL.path)) }
    private let network = NWPathMonitor()
    private var path: NWPath?
    /// A refresh that waits for the VPN, which was just asked to connect.
    private var resume: (until: Date, interactive: Bool)?
    /// The refresh had to wait for mobile data to be turned off, so it has to be turned on again afterwards.
    private var mobileDataPaused = false
    var enabled: Bool { defaults.object(forKey: "StrataAutoRefreshEnabled") as? Bool ?? true }
    var days: Int { StrataRefreshPolicy.intervalDays(defaults.object(forKey: "StrataAutoRefreshDays") as? Int ?? 3) }
    var lastSuccess: Date? { defaults.object(forKey: "StrataRefreshLastSuccess") as? Date }
    var nextDue: Date { StrataRefreshPolicy.due(lastSuccess: lastSuccess, expiry: installedExpiry, days: days) }
    private var lastAttempt: Date? { defaults.object(forKey: "StrataRefreshLastAttempt") as? Date }
    private var remindersOn: Bool { defaults.object(forKey: "StrataRefreshReminders") as? Bool ?? true }
    /// Mobile data is the only way to the internet right now.
    var mobileOnly: Bool { path.map { $0.usesInterfaceType(.cellular) && !$0.usesInterfaceType(.wifi) && !$0.usesInterfaceType(.wiredEthernet) } ?? false }
    private var cellularBlocked: Bool { !(defaults.object(forKey: "StrataAutoRefreshCellular") as? Bool ?? true) && mobileOnly }
    private var anotherRefreshRunning: Bool { defaults.double(forKey: "StrataShortcutRefreshRunningUntil") >= Date().timeIntervalSince1970 }
    private override init() {
        let previous = LCUtils.appGroupUserDefault.string(forKey: "StrataRefreshStatus") ?? "No refresh attempted yet."
        status = previous.hasPrefix("Refreshing") ? "The previous refresh did not return a result. Check the expiry date below or refresh again." : previous
        super.init()
        network.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in
                guard let self else { return }
                self.path = path
                // The VPN was probably just connected or disconnected.
                if UIApplication.shared.applicationState == .active { self.checkDue() }
            }
        }
        network.start(queue: DispatchQueue(label: "Strata.Refresh.Network"))
    }

    // MARK: Background

    /// Must run before the app finishes launching.
    func register() {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.oldIdentifier)
        for identifier in [Self.appRefreshIdentifier, Self.processingIdentifier] {
            BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
                Task { @MainActor in StrataAutoRefresh.shared.runInBackground(task) }
            }
        }
        // Background refreshes happen while the iPhone is locked, when the strictest protection hides this file.
        try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: LiveBoardBuiltInJIT.pairingURL.path)
        StrataVPN.start()
        UNUserNotificationCenter.current().delegate = self   // before launching ends, or the tap that opened Strata is lost
        schedule()
        planReminders()
    }
    private func runInBackground(_ task: BGTask) {
        schedule()   // the next one, whatever happens to this one
        let work = Task { @MainActor in
            await self.networkKnown()
            let done = await self.refreshIfDue(background: true)
            task.setTaskCompleted(success: done)
        }
        task.expirationHandler = {
            Task { @MainActor in
                if self.busy { self.cancel(message: "iOS ended the background refresh early. Strata tries again later.") }
                work.cancel()
            }
        }
    }
    /// Asks iOS for background time. iOS picks the moment, usually from how often Strata is opened.
    func schedule() {
        defaults.set(nextDue, forKey: "StrataRefreshNextDue")   // for the Shortcut, which can't read the expiry itself
        for identifier in [Self.appRefreshIdentifier, Self.processingIdentifier] { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier) }
        guard enabled, nativeReady else { return }
        let earliest = StrataRefreshPolicy.nextRequest(now: Date(), lastSuccess: lastSuccess, lastAttempt: lastAttempt, expiry: installedExpiry, days: days)
        let quick = BGAppRefreshTaskRequest(identifier: Self.appRefreshIdentifier)
        quick.earliestBeginDate = earliest
        let long = BGProcessingTaskRequest(identifier: Self.processingIdentifier)
        long.earliestBeginDate = earliest; long.requiresNetworkConnectivity = true; long.requiresExternalPower = false
        for request in [quick, long] {
            do { try BGTaskScheduler.shared.submit(request) } catch { NSLog("[Strata refresh] iOS didn't accept %@: %@", request.identifier, "\(error)") }
        }
    }

    // MARK: Reminders

    static func allowNotifications() { UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in Task { @MainActor in shared.planReminders() } } }
    /// Local notifications for the days in which a refresh didn't work out. They are planned ahead because Strata can't
    /// count on running then, and planned again after every refresh, so they only appear when something needs you.
    func planReminders() {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [Self.expiryNotice] + StrataRefreshPolicy.Notice.allCases.map { Self.noticePrefix + $0.rawValue })
        guard remindersOn, let expiry = installedExpiry else { return }
        for (notice, date) in StrataRefreshPolicy.notices(now: Date(), expiry: expiry, due: nextDue, automatic: enabled) {
            let content = UNMutableNotificationContent(), ends = expiry.formatted(.dateTime.weekday(.wide).hour().minute())
            switch notice {
            case .waiting: content.title = "Strata's refresh is waiting"
            case .twoDays: content.title = "Strata expires in 2 days"
            case .oneDay: content.title = "Strata expires soon"
            case .lastHours: content.title = "Last chance to refresh Strata"
            }
            content.body = nativeReady ? "Tap to refresh it now. It works until \(ends)." : "Tap to sign in and pair, so that it can refresh. It works until \(ends)."
            content.sound = .default
            content.threadIdentifier = "com.strata.refresh"
            let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
            center.add(UNNotificationRequest(identifier: Self.noticePrefix + notice.rawValue, content: content, trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)))
        }
    }
    private static func notifyNow(_ title: String, _ body: String) {
        let content = UNMutableNotificationContent(); content.title = title; content.body = body
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "com.strata.refresh.result", content: content, trigger: nil))
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) { done([.banner, .list]) }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler done: @escaping () -> Void) {
        let identifier = response.notification.request.identifier
        done()
        guard identifier.hasPrefix("com.strata.refresh.notice."), response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_200_000_000)   // Strata may only just be starting
            guard !self.busy else { return }
            // It may have been refreshed since the reminder appeared.
            if Date() < self.nextDue { self.reloadStatus(); return }
            self.refreshFromReminder()
        }
    }

    // MARK: Checking

    func settingsChanged() {
        objectWillChange.send()
        schedule(); planReminders()
        if enabled { checkDue() }
        else if busy { cancel(message: "Automatic refresh was turned off.") }
    }
    func reloadStatus() {
        if let value = defaults.string(forKey: "StrataRefreshStatus"), !busy { status = value }
        objectWillChange.send()
    }
    /// Strata came to the front, or the network changed while it was there.
    func checkDue() {
        reloadStatus()
        guard StrataWelcomeState.completed else { return }
        if let resume, !busy {
            self.resume = nil
            guard resume.until > Date() else { return }
            Task { await finishConnecting(interactive: resume.interactive) }
            return
        }
        Task { _ = await refreshIfDue(background: false) }
    }
    /// Waits up to two seconds for the first news about the network, which an app that was just started doesn't have.
    func networkKnown() async {
        for _ in 0..<20 where path == nil { try? await Task.sleep(nanoseconds: 100_000_000) }
    }
    /// Whether the VPN is on: only a VPN has an address next to the one Strata uses for this iPhone (10.7.x.x). LocalDevVPN
    /// gives itself 10.7.1.1 and the iPhone 10.7.0.1, so only the first two numbers match. WireGuard has 10.7.0.10.
    static func vpnConnected() -> Bool {
        let device = LCUtils.appGroupUserDefault.string(forKey: "StrataJITDeviceAddress") ?? "10.7.0.1"
        let network = device.components(separatedBy: "/")[0].split(separator: ".").prefix(2).joined(separator: ".") + "."
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return false }
        defer { freeifaddrs(list) }
        for item in sequence(first: list, next: { $0?.pointee.ifa_next }) {
            guard let entry = item?.pointee, let address = entry.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  String(cString: entry.ifa_name).hasPrefix("utun") else { continue }
            var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            if String(cString: text).hasPrefix(network) { return true }
        }
        return false
    }
    static func tunnelAnswers(within seconds: Double) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        repeat {
            if await tunnelReachable() { return true }
            try? await Task.sleep(nanoseconds: 500_000_000)
        } while Date() < end && !Task.isCancelled
        return false
    }
    /// Whether something answers at the iPhone's own address, which only the VPN makes reachable.
    static func tunnelReachable() async -> Bool {
        StrataVPN.ready()
        let defaults = LCUtils.appGroupUserDefault
        let address = (defaults.string(forKey: "StrataJITDeviceAddress") ?? "10.7.0.1").components(separatedBy: "/")[0]
        let port = UInt16(defaults.string(forKey: "StrataJITRemotePairPort") ?? "") ?? 49152
        let connection = NWConnection(host: NWEndpoint.Host(address), port: NWEndpoint.Port(rawValue: port) ?? 49152, using: .tcp)
        let answer = AsyncStream<Bool> { stream in
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: stream.yield(true); stream.finish()
                case .failed, .cancelled: stream.yield(false); stream.finish()
                default: break   // "waiting" also means not reachable yet; the time limit below ends it
                }
            }
            connection.start(queue: DispatchQueue(label: "Strata.Refresh.Tunnel"))
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { stream.yield(false); stream.finish() }
        }
        var reachable = false
        for await value in answer { reachable = value; break }
        connection.stateUpdateHandler = nil; connection.cancel()
        return reachable
    }
    /// Returns false only when a refresh was needed and didn't happen.
    private func refreshIfDue(background: Bool) async -> Bool {
        guard !checking else { return true }
        checking = true; defer { checking = false }
        let expiry = installedExpiry
        let prepared = StrataPreparedRefresh.current() != nil   // only the installing is left, also when it isn't due yet
        guard enabled || prepared, !busy, !anotherRefreshRunning, !DataManager.shared.model.isJITModalOpen,
              prepared || Date() >= nextDue else { return true }
        // On mobile data the first part can be done as long as the VPN is on; the second then waits for Wi-Fi.
        var possible = false, tunnel = false
        if nativeReady, !cellularBlocked {
            // Mobile data was perhaps turned off this second, and the VPN needs a moment to settle.
            if prepared && !mobileOnly && Self.vpnConnected() { tunnel = await Self.tunnelAnswers(within: 10) }
            else { tunnel = await Self.tunnelReachable() }
            possible = tunnel || (mobileOnly && !prepared && Self.vpnConnected())
        }
        if prepared && mobileOnly { possible = false }
        if possible {
            guard !busy, !anotherRefreshRunning else { return true }
            // After a failure, wait an hour before trying by itself again. The rest of a prepared one doesn't involve Apple.
            let recent = Date().timeIntervalSince(lastAttempt ?? .distantPast) < 3
            if prepared ? !recent : StrataRefreshPolicy.shouldAttempt(now: Date(), lastSuccess: lastSuccess, lastAttempt: lastAttempt, expiry: expiry, days: days) {
                start(interactive: false)
                await operation?.value
                return defaults.object(forKey: "StrataRefreshLastSuccess") as? Date ?? .distantPast > Date().addingTimeInterval(-600)
            }
        }
        if background { noteMissed(tunnel: tunnel, prepared: prepared) } else { remind(expiry: expiry) }
        return false
    }
    /// Only when Strata can't do it alone and time is running out.
    private func remind(expiry: Date?) {
        guard !showReminder, let expiry, expiry.timeIntervalSinceNow < StrataRefreshPolicy.urgent,
              Date().timeIntervalSince(lastPrompt ?? .distantPast) > 6 * 3600,
              defaults.double(forKey: "StrataRefreshSnoozedUntil") < Date().timeIntervalSince1970 else { return }
        let hours = Int(expiry.timeIntervalSinceNow / 3600)
        reminderMessage = hours > 0 ? "Strata stops opening in about \(hours) hour\(hours == 1 ? "" : "s")." : "Strata's signature is about to expire."
        if !nativeReady { reminderMessage += " Sign in and pair once, then it refreshes itself." }
        else if cellularBlocked { reminderMessage += " Connect to Wi-Fi, or allow mobile data in Settings → Refresh." }
        else if mobileOnly && StrataVPN.usesWireGuard { reminderMessage += " Connect to Wi-Fi, then tap Refresh." }
        else if mobileOnly && !shortcutHandlesMobileData { reminderMessage += " Connect to Wi-Fi, or tap Refresh and turn mobile data off for a moment when Strata asks." }
        else { reminderMessage += StrataVPN.usesWireGuard ? (StrataVPN.canTurnOnWireGuard ? " Refresh connects WireGuard and does the rest." : " Turn on WireGuard, then tap Refresh.") : StrataVPN.usesLocalDevVPN ? " Refresh connects LocalDevVPN and does the rest." : " Set up the VPN in Settings → Refresh." }
        lastPrompt = Date(); showReminder = true
    }
    func snooze() { defaults.set(Date().addingTimeInterval(6 * 3600).timeIntervalSince1970, forKey: "StrataRefreshSnoozedUntil") }
    /// Why a background refresh didn't happen, for Settings → Refresh.
    private func noteMissed(tunnel: Bool, prepared: Bool) {
        let reason: String
        if !nativeReady { reason = "Strata isn't signed in and paired yet." }
        else if cellularBlocked { reason = "it's waiting for Wi-Fi, because mobile data isn't allowed below." }
        else if prepared && mobileOnly { reason = "the new signature is ready and waits for Wi-Fi." }
        else if !tunnel { reason = "\(StrataVPN.name) wasn't connected." }
        else { return }
        setStatus("Tried on \(Date().formatted(date: .abbreviated, time: .shortened)): " + reason)
    }
    /// The Shortcut of r75 turns mobile data off and on itself.
    var shortcutHandlesMobileData: Bool { !StrataVPN.usesWireGuard && defaults.bool(forKey: "StrataVPNAutomationSetupConfirmed") && defaults.string(forKey: "StrataRefreshShortcutName") == Self.shortcutName }
    static let shortcutName = "Strata Auto Refresh"
    func refreshFromReminder() {
        showReminder = false
        if !nativeReady { NotificationCenter.default.post(name: Notification.Name("StrataOpenRefreshSetup"), object: nil) }
        else if mobileOnly && shortcutHandlesMobileData { launchRefreshShortcut() }
        else { run() }
    }
    func launchRefreshShortcut() {
        showReminder = false
        guard defaults.bool(forKey: "StrataVPNAutomationSetupConfirmed") else {
            setStatus("Set up the Shortcut in Refresh settings first.")
            NotificationCenter.default.post(name: Notification.Name("StrataOpenRefreshSetup"), object: nil)
            return
        }
        // The Shortcut normally stops when no refresh is due; this one was asked for.
        defaults.set(Date().timeIntervalSince1970 + 120, forKey: "StrataRefreshRequestedUntil")
        let name = defaults.string(forKey: "StrataRefreshShortcutName") ?? "Set VPN"
        var link = URLComponents(string: "shortcuts://run-shortcut")!
        link.queryItems = [URLQueryItem(name: "name", value: name)]
        let url = link.url!
        UIApplication.shared.open(url, options: [:]) { success in
            if !success { Task { @MainActor in self.setStatus("Could not open Shortcuts. Check that “\(name)” is installed.") } }
        }
    }

    // MARK: Refreshing

    /// The Refresh button.
    func run() {
        guard !busy else { return }
        guard !anotherRefreshRunning else { setStatus("A scheduled Shortcut refresh is already active."); return }
        guard nativeReady else { setStatus("Set up Apple Account & Signing first: sign in and make a pairing file."); return }
        guard !cellularBlocked else { setStatus("Waiting for Wi-Fi. Allow mobile data below to refresh without it."); return }
        connectAndStart(interactive: true)
    }
    /// Turns the VPN on first when it is off, and comes straight back: LocalDevVPN has a link for that, WireGuard needs the
    /// Shortcut from Settings → Refresh → VPN. Without it the refresh waits for a while until WireGuard was turned on.
    private func connectAndStart(interactive: Bool) {
        Task { @MainActor in
            var on = Self.vpnConnected()
            if !on { on = await Self.tunnelReachable() }
            if on { if !busy { start(interactive: interactive) }; return }
            if StrataVPN.usesWireGuard {
                resume = (Date().addingTimeInterval(300), interactive)
                if StrataVPN.canTurnOnWireGuard {
                    setStatus("Connecting WireGuard…")
                    if await StrataVPN.turnOnWireGuard() { return }
                }
                setStatus("Turn on “Strata” in the WireGuard app, then come back. The refresh starts by itself. Under VPN below you can let Strata turn it on.")
                return
            }
            setStatus("Connecting LocalDevVPN…")
            resume = (Date().addingTimeInterval(120), interactive)
            let link = URL(string: "localdevvpn://enable?scheme=\(LCUtils.appUrlScheme() ?? "livecontainer")")!
            guard await UIApplication.shared.open(link) else {
                resume = nil
                setStatus("No VPN app is set up yet. Do that below, under “Set up once”, then refresh again.")
                return
            }
        }
    }
    /// The Shortcut that turns WireGuard on is gone or stopped with an error.
    func vpnSwitchFailed() {
        guard !busy else { return }
        setStatus("The Shortcut “\(StrataVPN.switchName)” didn't work. Turn on “Strata” in the WireGuard app, or set the Shortcut up again under VPN.")
    }
    /// Back from the VPN app.
    private func finishConnecting(interactive: Bool) async {
        guard await Self.tunnelAnswers(within: 20) || Self.vpnConnected() else {
            setStatus("\(StrataVPN.nameAtStart) didn't connect. Open it, turn it on, then come back: Strata refreshes when it's due, or tap Refresh now.")
            return
        }
        if !busy && !anotherRefreshRunning { start(interactive: interactive) }
    }
    /// A Shortcut refreshed Strata.
    func refreshedElsewhere(_ message: String) {
        defaults.set(Date(), forKey: "StrataRefreshLastSuccess")
        if !busy { setStatus(message) }
        planReminders(); schedule()
    }
    /// `interactive` may also sign Strata again, which closes it, so that never happens by itself.
    private func start(interactive: Bool) {
        busy = true
        defaults.set(Date(), forKey: "StrataRefreshLastAttempt")
        // Signing Strata again takes longer than renewing its profiles.
        let limit = interactive ? 300.0 : 90.0
        defaults.set(Date().timeIntervalSince1970 + limit + 30, forKey: "StrataNativeRefreshRunningUntil")
        let current = UUID(); token = current
        setStatus("Refreshing Strata…")
        watchdog = Task { @MainActor in
            do { try await Task.sleep(nanoseconds: UInt64(limit * 1_000_000_000)) } catch { return }
            guard self.token == current else { return }
            self.cancel(message: "The refresh timed out. Check \(StrataVPN.name) and the pairing file, then retry.")
        }
        operation = Task { @MainActor in
            var failure: String?, message = ""
            do { message = try await StrataAppleAccount.shared.runRefresh(interactive: interactive) }
            catch { failure = error.localizedDescription; if error is StrataMobileDataError { self.mobileDataPaused = true } }
            guard self.token == current else { return }
            self.complete(error: failure, success: message)
        }
    }
    func cancel(message: String) {
        guard busy else { return }
        // Clear our token before cancellation can deliver a late completion.
        let running = operation
        complete(error: message, success: "")
        running?.cancel()
    }
    private func complete(error: String?, success: String) {
        token = nil; watchdog?.cancel(); watchdog = nil; operation = nil; busy = false
        defaults.removeObject(forKey: "StrataNativeRefreshRunningUntil")
        if let error { setStatus(error) }
        else { defaults.set(Date(), forKey: "StrataRefreshLastSuccess"); showReminder = false
            if mobileDataPaused {
                mobileDataPaused = false
                if !mobileOnly { Self.notifyNow("Strata is refreshed", "You can turn mobile data on again.") }
            }
            setStatus(success)
        }
        planReminders()
        schedule()
    }
    private func setStatus(_ value: String) { status = value; defaults.set(value, forKey: "StrataRefreshStatus") }
}

/// What has to be done once so that Strata refreshes itself from then on.
struct StrataRefreshChecklist: View {
    var openShortcut: () -> Void
    @ObservedObject private var refresh = StrataAutoRefresh.shared
    @ObservedObject private var apple = StrataAppleAccount.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var paired = false
    @State private var vpnReady = false
    @State private var vpnOn = false
    @State private var background = false
    @State private var notifications = UNAuthorizationStatus.notDetermined
    @State private var automationRan: Date?
    var body: some View {
        Group {
            NavigationLink { StrataAppleAccountView() } label: { row(refresh.nativeReady || apple.signedIn, "Signed in with your Apple ID", "Sign in with your Apple ID") }
            NavigationLink { StrataPairingView() } label: { row(paired, "Paired with this iPhone", "Pair this iPhone") }
            NavigationLink { StrataVPNSetupView() } label: {
                row(vpnReady, vpnOn ? "\(StrataVPN.nameAtStart) is set up and on" : "\(StrataVPN.nameAtStart) is set up (off now)", "Set up the VPN")
            }.accessibilityIdentifier("refresh.vpn")
            Button {
                if notifications == .notDetermined { StrataAutoRefresh.allowNotifications(); Task { try? await Task.sleep(nanoseconds: 4_000_000_000); await update() } }
                else { openSettings() }
            } label: { row(notifications == .authorized || notifications == .provisional, "Reminders are allowed", "Allow reminders") }
            Button { openSettings() } label: {
                VStack(alignment: .leading, spacing: 3) {
                    row(background, "Background App Refresh is on", "Turn on Background App Refresh (optional)")
                    if !background { Text("Off for Strata, or for all apps: Settings › General › Background App Refresh. Low Power Mode turns it off too.").font(.caption).foregroundStyle(.secondary) }
                }
            }
            Button { openShortcut() } label: {
                row(automationRan != nil, "Daily automation last ran \(automationRan?.formatted(date: .abbreviated, time: .shortened) ?? "")", "Add the daily automation")
            }.accessibilityIdentifier("refresh.automation")
        }
        .task { await update() }
        .onChange(of: scenePhase) { phase in if phase == .active { Task { await update() } } }
    }
    private func row(_ done: Bool, _ yes: String, _ no: String) -> some View {
        Label { Text(done ? yes : no).foregroundStyle(.primary) } icon: { Image(systemName: done ? "checkmark.circle.fill" : "circle.dashed").foregroundStyle(done ? Color.green : Color.orange) }
    }
    private func openSettings() { if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) } }
    private func update() async {
        paired = FileManager.default.fileExists(atPath: LiveBoardBuiltInJIT.pairingURL.path)
        vpnOn = StrataAutoRefresh.vpnConnected()
        if StrataVPN.usesWireGuard {
            // iOS doesn't tell whether WireGuard has the tunnel, so it has to have worked once.
            if vpnOn { StrataVPN.ready(); for _ in 0..<10 where !StrataLoopback.shared.connected { try? await Task.sleep(nanoseconds: 100_000_000) } }
            if StrataLoopback.shared.connected { LCUtils.appGroupUserDefault.set(true, forKey: "StrataWireGuardWorked") }
            vpnReady = LCUtils.appGroupUserDefault.bool(forKey: "StrataWireGuardWorked")
        } else { vpnReady = vpnOn || StrataVPN.localDevInstalled }
        background = UIApplication.shared.backgroundRefreshStatus == .available
        // Written by the Shortcut's first step, so it shows whether the automation really runs.
        automationRan = LCUtils.appGroupUserDefault.object(forKey: "StrataAutomationLastRun") as? Date
        notifications = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }
}

struct StrataAutoRefreshSettings: View {
    @ObservedObject private var refresh = StrataAutoRefresh.shared
    @AppStorage("StrataAutoRefreshEnabled", store: LCUtils.appGroupUserDefault) private var enabled = true
    @AppStorage("StrataAutoRefreshDays", store: LCUtils.appGroupUserDefault) private var days = 3
    @AppStorage("StrataAutoRefreshCellular", store: LCUtils.appGroupUserDefault) private var cellular = true
    @AppStorage("StrataRefreshReminders", store: LCUtils.appGroupUserDefault) private var reminders = true
    @AppStorage("StrataVPNAutomationSetupConfirmed", store: LCUtils.appGroupUserDefault) private var automationReady = false
    @State private var setup = false
    @ObservedObject private var account = StrataAppleAccount.shared
    var body: some View {
        Form {
            Section {
                if let date = refresh.installedExpiry { value("Strata works until", date) }
                if enabled { value("Next automatic refresh", max(refresh.nextDue, .now)) }
                if let date = refresh.lastSuccess { value("Last refresh", date) }
                Text(refresh.status).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled).accessibilityIdentifier("refresh.status")
                if refresh.nativeReady {
                    if account.refreshing { ProgressView(value: account.refreshProgress); Text(account.status).font(.footnote).foregroundStyle(.secondary) }
                    Button(refresh.busy ? "Refreshing…" : "Refresh now") { refresh.run() }.disabled(refresh.busy).accessibilityIdentifier("refresh.now")
                    if automationReady { Button("Refresh with the Shortcut") { refresh.launchRefreshShortcut() }.disabled(refresh.busy) }
                } else {
                    NavigationLink { StrataAppleAccountView() } label: { Label("Set up refresh: sign in and pair", systemImage: "person.crop.circle.badge.exclamationmark") }
                }
                if refresh.busy { Button("Cancel refresh", role: .cancel) { refresh.cancel(message: "Refresh cancelled.") } }
            } footer: { Text(StrataVPN.usesWireGuard ? (StrataVPN.canTurnOnWireGuard ? "Refresh now turns WireGuard on by itself when it is off." : "Turn on “Strata” in WireGuard first, or let Strata do it: see VPN below.") : StrataVPN.usesLocalDevVPN ? "Refresh now turns LocalDevVPN on by itself when it is off." : "Set up the VPN below first.") }
            Section {
                StrataRefreshChecklist { setup = true }
            } header: { Text("Set up once") } footer: {
                Text("With all of these done there is nothing left to do. The daily automation matters most: it refreshes Strata even if you never open it" + (StrataVPN.usesLocalDevVPN ? ", with the VPN off and on mobile data." : StrataVPN.usesWireGuard ? ", with the VPN off. After a day on mobile data it finishes when the iPhone joins Wi-Fi." : "."))
            }
            Section {
                Toggle("Refresh automatically", isOn: $enabled).accessibilityIdentifier("refresh.automatic")
                Picker("Refresh every", selection: $days) {
                    ForEach(1...5, id: \.self) { value in Text(value == 1 ? "1 day" : "\(value) days").tag(value) }
                }
                Toggle("Use mobile data too", isOn: $cellular)
                Toggle("Remind me before Strata expires", isOn: $reminders).accessibilityIdentifier("refresh.reminders")
            } header: { Text("Options") } footer: {
                Text("A refresh uses little data. " + (StrataVPN.usesWireGuard ? "On mobile data Strata gets the new signature ready and gives it to iOS on the next Wi-Fi." : "iOS usually accepts the new signature only while mobile data is off for a few seconds: the automation does that by itself, otherwise Strata asks you or finishes on the next Wi-Fi.") + "\n\nReminders come 2 days, 1 day and 3 hours before Strata expires, and only if refreshing didn't work by then.")
            }
        }
        .navigationTitle("Refresh").navigationBarTitleDisplayMode(.inline)
        .onAppear { refresh.reloadStatus() }
        .sheet(isPresented: $setup) { StrataVPNAutomationGuide {
            LCUtils.appGroupUserDefault.set(StrataAutoRefresh.shortcutName, forKey: "StrataRefreshShortcutName")
            automationReady = true; enabled = true; refresh.settingsChanged(); setup = false
        } }
        .onChange(of: enabled) { _ in refresh.settingsChanged() }
        .onChange(of: days) { _ in refresh.settingsChanged() }
        .onChange(of: cellular) { _ in refresh.settingsChanged() }
        .onChange(of: reminders) { on in if on { StrataAutoRefresh.allowNotifications() }; refresh.planReminders() }
    }
    private func value(_ title: String, _ date: Date) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            Text(date.formatted(date: .complete, time: .shortened))
        }
    }
}
