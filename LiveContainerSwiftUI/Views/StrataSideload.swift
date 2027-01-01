import SwiftUI
import UniformTypeIdentifiers

// One page for everything that is installed through Apple: Strata, the apps it put on the Home Screen, updates,
// refreshing and what has to be set up for it. Laid out like My Apps in SideStore.

struct StrataSideloadView: View {
    @ObservedObject private var refresh = StrataAutoRefresh.shared
    @ObservedObject private var account = StrataAppleAccount.shared
    @ObservedObject private var store = StrataHomeScreenApps.shared
    @AppStorage("StrataAutoRefreshEnabled", store: LCUtils.appGroupUserDefault) private var enabled = true
    @AppStorage("StrataAutoRefreshDays", store: LCUtils.appGroupUserDefault) private var days = 3
    @AppStorage("StrataAutoRefreshCellular", store: LCUtils.appGroupUserDefault) private var cellular = true
    @AppStorage("StrataRefreshReminders", store: LCUtils.appGroupUserDefault) private var reminders = true
    @AppStorage("StrataVPNAutomationSetupConfirmed", store: LCUtils.appGroupUserDefault) private var automationReady = false
    @AppStorage("StrataUpdateResult", store: LCUtils.appGroupUserDefault) private var updateResult = ""
    @Environment(\.scenePhase) private var scenePhase
    @State private var packages: [StrataPackage] = []
    @State private var choosing = false
    @State private var reading = false
    @State private var sheet: Sheet?
    @State private var deleting: StrataHomeScreenApp?
    @State private var message = ""
    @State private var setUp = false

    private enum Sheet: Identifiable {
        case install(StrataPackage), strata, app(StrataHomeScreenApp), automation
        var id: String {
            switch self { case .install(let package): return "install" + package.file.path; case .strata: return "strata"; case .app(let app): return app.id; case .automation: return "automation" }
        }
    }
    private var newest: StrataPackage? { packages.first { $0.strataRevision > (StrataVersion.revision ?? 0) } }
    /// Installing, updating and deleting use the same progress as a refresh, but aren't one.
    private var installing: Bool { account.refreshing && !refresh.busy }

    var body: some View {
        List {
            if installing || reading { activity }
            if let newest, !installing { update(newest) }
            if !refresh.nativeReady { setup }
            installed
            automatic
            if refresh.nativeReady { setup }
        }
        .navigationTitle("Sideload & Refresh").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { choosing = true } label: { Image(systemName: "plus") }
                    .disabled(account.refreshing || reading).accessibilityLabel("Install an app").accessibilityIdentifier("sideload.add")
            }
        }
        .task { account.restoreSignIn(); refresh.reloadStatus(); await search(); await store.check() }
        .onChange(of: scenePhase) { phase in if phase == .active { Task { await search(); await store.check() } } }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.ipa, .tipa]) { result in
            Task {
                message = ""; reading = true; defer { reading = false }
                do { sheet = .install(try await StrataPackage.read(try result.get())) }
                catch { if (error as? CocoaError)?.code != .userCancelled { message = error.localizedDescription } }
            }
        }
        .sheet(item: $sheet) { item in
            switch item {
            case .install(let package): StrataInstallSheet(package: package) { extensions, memory in install(package, extensions: extensions, extraMemory: memory) }
            case .strata: StrataVersionsSheet(packages: packages) { package in sheet = nil; later { sheet = .install(package) } }
            case .app(let app): StrataSideloadedAppSheet(id: app.id) { sheet = nil; later { deleting = app } }
            case .automation: StrataVPNAutomationGuide {
                LCUtils.appGroupUserDefault.set(StrataAutoRefresh.shortcutName, forKey: "StrataRefreshShortcutName")
                automationReady = true; enabled = true; refresh.settingsChanged(); sheet = nil
            }
            }
        }
        .alert("Delete \(deleting?.name ?? "this app") from this iPhone?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Delete", role: .destructive) { if let app = deleting { run { try await account.deleteHomeScreenApp(app) } }; deleting = nil }
            Button("Cancel", role: .cancel) { deleting = nil }
        } message: { Text("Everything saved in the app is deleted too. This can't be undone.") }
        .onChange(of: enabled) { _ in refresh.settingsChanged() }
        .onChange(of: days) { _ in refresh.settingsChanged() }
        .onChange(of: cellular) { _ in refresh.settingsChanged() }
        .onChange(of: reminders) { on in if on { StrataAutoRefresh.allowNotifications() }; refresh.planReminders() }
    }

    // MARK: Sections

    /// First for a new user, last once refreshing is possible.
    private var setup: some View {
        Section {
            StrataRefreshChecklist(openShortcut: { sheet = .automation }, complete: $setUp)
        } header: { Text("Set up once") } footer: { Text(setupNote) }
    }
    private var activity: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                if reading { HStack(spacing: 10) { ProgressView(); Text("Checking the app…") } }
                else { ProgressView(value: account.refreshProgress); Text(account.status).font(.footnote).foregroundStyle(.secondary) }
            }.padding(.vertical, 4).accessibilityIdentifier("sideload.progress")
        }
    }
    private func update(_ package: StrataPackage) -> some View {
        Section("Update available") {
            StrataSideloadRow(icon: StrataSideloadRow.strataIcon, name: "Strata", detail: "\(StrataVersion.display) → \(package.strataVersion)", caption: nil) {
                StrataPill(text: "Update", color: .blue) { sheet = .install(package) }.disabled(account.refreshing).accessibilityIdentifier("sideload.update")
            }
        }
    }
    private var installed: some View {
        Section {
            strataRow
            ForEach(store.apps) { app in row(app) }
            if !note.isEmpty {
                HStack(alignment: .firstTextBaseline) {
                    Text(note).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled).accessibilityIdentifier("sideload.status")
                    Spacer(minLength: 0)
                    if refresh.busy { Button("Cancel") { refresh.cancel(message: "Refresh cancelled.") }.font(.footnote).buttonStyle(.borderless) }
                }
            }
        } header: {
            HStack {
                Text("Installed")
                Spacer()
                Button { message = ""; refresh.run() } label: { Text(refresh.busy ? "Refreshing…" : "Refresh All").font(.subheadline.weight(.semibold)) }
                    .disabled(account.refreshing || refresh.busy).textCase(nil).accessibilityIdentifier("sideload.refreshAll")
            }
        } footer: { Text(slots) }
    }
    private var strataRow: some View {
        StrataSideloadRow(icon: StrataSideloadRow.strataIcon, name: "Strata", detail: StrataVersion.display, caption: "Expires in", expiry: refresh.installedExpiry, problem: nil, open: { sheet = .strata }) {
            pill(nil, expiry: refresh.installedExpiry, name: "Strata")
        }
        .contextMenu {
            Button { refresh.run(.strata) } label: { Label("Refresh", systemImage: "arrow.clockwise") }.disabled(account.refreshing)
            Button { sheet = .strata } label: { Label("Versions", systemImage: "clock.arrow.circlepath") }
        }
        .accessibilityIdentifier("sideload.row.strata")
    }
    private func row(_ app: StrataHomeScreenApp) -> some View {
        let gone = store.missing.contains(app.id)
        return StrataSideloadRow(icon: StrataPhoneApps.savedIcon(for: app.id, name: app.name), name: app.name, detail: app.version.isEmpty ? nil : app.version, caption: gone ? nil : "Expires in",
                                 expiry: app.expires, problem: gone ? "No longer on this iPhone" : app.problem.map { "Not refreshed: " + $0 }, open: { sheet = .app(app) }) {
            if gone { StrataPill(text: "Remove", color: .gray) { store.forget(app.id) } }
            else { pill(app.id, expiry: app.expires, name: app.name) }
        }
        .contextMenu {
            Button { message = ""; refresh.run(.app(app.id)) } label: { Label("Refresh", systemImage: "arrow.clockwise") }.disabled(account.refreshing || gone)
            Button { sheet = .app(app) } label: { Label("Info", systemImage: "info.circle") }
            Button { store.forget(app.id) } label: { Label("Remove from List", systemImage: "minus.circle") }
            if !gone { Button(role: .destructive) { deleting = app } label: { Label("Delete App…", systemImage: "trash") }.disabled(account.refreshing) }
        }
        .swipeActions { Button("Remove") { store.forget(app.id) }.tint(.orange) }
        .accessibilityIdentifier("sideload.row." + app.id)
    }
    /// The days left; a tap refreshes that app.
    private func pill(_ id: String?, expiry: Date?, name: String) -> some View {
        StrataPill(text: expiry.map { StrataRefreshPolicy.timeLeft(now: Date(), expiry: $0) } ?? "Refresh", color: StrataPill.color(expiry),
                   progress: refresh.busy && refresh.scope.covers(id) ? account.refreshProgress : nil) {
            message = ""; refresh.run(id.map { .app($0) } ?? .strata)
        }
        .disabled(account.refreshing || refresh.busy)
        .accessibilityLabel("Refresh \(name), \(expiry.map { StrataRefreshPolicy.timeLeft(now: Date(), expiry: $0) } ?? "expiry unknown")")
        .accessibilityIdentifier("sideload.refresh." + (id ?? "strata"))
    }
    private var automatic: some View {
        Section {
            Toggle("Refresh automatically", isOn: $enabled).accessibilityIdentifier("refresh.automatic")
            if enabled {
                Picker("Refresh every", selection: $days) { ForEach(1...5, id: \.self) { value in Text(value == 1 ? "1 day" : "\(value) days").tag(value) } }
                HStack { Text("Next refresh"); Spacer(); Text(refresh.nextDue <= Date() ? "As soon as possible" : refresh.nextDue.formatted(.dateTime.weekday(.wide).hour().minute())).foregroundStyle(.secondary) }
            }
            Toggle("Use mobile data too", isOn: $cellular)
            Toggle("Remind me before Strata expires", isOn: $reminders).accessibilityIdentifier("refresh.reminders")
            if automationReady { Button("Run the Shortcut now") { refresh.launchRefreshShortcut() }.disabled(refresh.busy || account.refreshing) }
        } header: { Text("Automatic refresh") } footer: {
            Text("All apps above are refreshed together. " + (StrataVPN.usesWireGuard ? "On mobile data Strata gets the new signature ready and gives it to iOS on the next Wi-Fi." : "On mobile data iOS usually accepts the new signature only while mobile data is off for a few seconds: the daily automation does that by itself, otherwise Strata asks you or finishes on the next Wi-Fi."))
        }
    }

    // MARK: Wording

    private var note: String {
        if refresh.busy { return account.refreshing && !account.status.isEmpty ? account.status : refresh.status }
        if !message.isEmpty { return message }
        // The result of an update is news only until the next refresh.
        return refresh.status.isEmpty ? updateResult : refresh.status
    }
    private var slots: String {
        var parts = [String]()
        if StrataInstallSigning.current.free {
            let used = store.apps.filter { !store.missing.contains($0.id) }.count + 1
            parts.append("\(used) of 3 apps used. A free Apple account allows three at a time, Strata included; apps inside Strata don't count.")
        }
        if account.signedIn { parts.append("\(account.appIDs.count) App ID\(account.appIDs.count == 1 ? "" : "s") registered" + (StrataInstallSigning.current.free ? " (at most 10 new ones in 7 days)." : ".")) }
        parts.append("Tap the days to refresh one app, or + to install another.")
        return parts.joined(separator: " ")
    }
    private var setupNote: String {
        if setUp { return "Everything is set up. Strata refreshes by itself." }
        return "With all of these done there is nothing left to do. The daily automation matters most: it refreshes your apps even if you never open Strata" + (StrataVPN.usesLocalDevVPN ? ", with the VPN off and on mobile data." : StrataVPN.usesWireGuard ? ", with the VPN off. After a day on mobile data it finishes when the iPhone joins a Wi-Fi." : ".")
    }

    // MARK: Actions

    private func later(_ action: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: action) }   // after the sheet is gone
    private func run(_ work: @escaping () async throws -> String) {
        message = ""
        Task { do { message = try await work() } catch { message = error.localizedDescription } }
    }
    private func install(_ package: StrataPackage, extensions: Bool, extraMemory: Bool) {
        sheet = nil
        run { package.isStrata ? try await account.updateStrata(package) : try await account.installOnHomeScreen(package, extensions: extensions, extraMemory: extraMemory) }
    }
    /// Strata packages in Strata's own folder in Files.
    private func search() async {
        let files = (try? FileManager.default.contentsOfDirectory(at: LCPath.docPath, includingPropertiesForKeys: nil)) ?? []
        var found: [StrataPackage] = []
        for file in files where file.pathExtension.lowercased() == "ipa" { if let package = try? await StrataPackage.read(file), package.isStrata { found.append(package) } }
        packages = found.sorted { $0.strataRevision > $1.strataRevision }
    }
}

// MARK: - Pieces

/// An app with its icon, name and a button at the end.
struct StrataSideloadRow<Accessory: View>: View {
    let icon: UIImage, name: String, detail: String?, caption: String?
    var expiry: Date? = nil
    var problem: String? = nil
    var open: (() -> Void)? = nil
    @ViewBuilder let accessory: () -> Accessory
    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 12) {
                Image(uiImage: icon).resizable().scaledToFill().frame(width: 54, height: 54).clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.primary.opacity(0.08))).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(.headline).foregroundStyle(.primary).lineLimit(2)
                    if let detail { Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8) }
                    if let problem { Text(problem).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle()).onTapGesture { open?() }
            .accessibilityElement(children: .combine).accessibilityAddTraits(open == nil ? [] : .isButton)
            VStack(spacing: 4) {
                if let caption, expiry.map({ $0 > Date() }) ?? false { Text(caption).font(.caption2).foregroundStyle(.secondary).accessibilityHidden(true) }
                accessory()
            }.fixedSize()
        }.padding(.vertical, 5)
    }
}
extension StrataSideloadRow where Accessory == EmptyView {
    static var strataIcon: UIImage { UIImage(contentsOfFile: Bundle.main.bundleURL.appendingPathComponent("AppIcon60x60@2x.png").path) ?? StrataPhoneApps.savedIcon(for: nil, name: "Strata") }
}

/// SideStore's round button: the days left, or a ring while it works.
struct StrataPill: View {
    let text: String, color: Color
    var progress: Double? = nil
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled
    static func color(_ expiry: Date?) -> Color {
        guard let left = expiry?.timeIntervalSinceNow else { return .blue }
        return left < 86_400 ? .red : left < StrataRefreshPolicy.urgent ? .orange : .green
    }
    var body: some View {
        Button(action: action) {
            Group {
                if let progress {
                    ZStack {
                        Circle().stroke(color.opacity(0.25), lineWidth: 3)
                        Circle().trim(from: 0, to: max(0.05, min(1, progress))).stroke(color, style: StrokeStyle(lineWidth: 3, lineCap: .round)).rotationEffect(.degrees(-90))
                    }.frame(width: 22, height: 22).animation(.easeOut, value: progress)
                } else { Text(text.uppercased()).font(.footnote.bold()).monospacedDigit().foregroundStyle(color) }
            }
            .frame(minWidth: 52, minHeight: 22).padding(.horizontal, 12).padding(.vertical, 5)
            .background(color.opacity(0.17), in: Capsule()).contentShape(Capsule())
            .opacity(isEnabled || progress != nil ? 1 : 0.5)
        }.buttonStyle(.borderless)
    }
}

// MARK: - Sheets

/// What is about to be installed: another app, or Strata over itself.
private struct StrataInstallSheet: View {
    let package: StrataPackage
    let install: (_ extensions: Bool, _ extraMemory: Bool) -> Void
    @ObservedObject private var account = StrataAppleAccount.shared   // signing in from here unlocks the button
    @Environment(\.dismiss) private var dismiss
    @State private var extensions = false
    @State private var extraMemory = false
    private var icon: UIImage { package.isStrata ? StrataSideloadRow.strataIcon : package.icon.flatMap(UIImage.init(data:)) ?? StrataPhoneApps.savedIcon(for: nil, name: package.name) }
    private var older: Bool { package.strataRevision < (StrataVersion.revision ?? 0) }
    private var ready: Bool { StrataAutoRefresh.shared.nativeReady }
    var body: some View {
        NavigationView {
            Form {
                Section {
                    StrataSideloadRow(icon: icon, name: package.name, detail: (package.isStrata ? package.strataVersion : "Version \(package.version)") + " · " + ByteCountFormatter.string(fromByteCount: Int64(clamping: package.unpackedSize), countStyle: .file), caption: nil) { EmptyView() }
                    if let warning = package.warning, !package.isStrata {
                        Label { Text(warning).font(.footnote) } icon: { Image(systemName: "exclamationmark.triangle.fill") }.foregroundStyle(.orange).accessibilityIdentifier("sideload.warning")
                    }
                    if package.isStrata, older { Label { Text("This is older than the Strata you have (\(StrataVersion.display)). Newer settings may not work in it.").font(.footnote) } icon: { Image(systemName: "exclamationmark.triangle.fill") }.foregroundStyle(.orange) }
                }
                if !package.isStrata {
                    Section {
                        Toggle("Extra memory", isOn: $extraMemory)
                        Toggle("Keep widgets and extensions", isOn: $extensions)
                    } footer: { Text("The app gets its own icon and runs directly in iOS, without Strata. Features that need Apple's approval, like notifications from a server or iCloud, don't work in apps signed this way.") }
                }
                if !ready { Section { NavigationLink { StrataAppleAccountView() } label: { Label("Sign in and pair this iPhone first", systemImage: "person.crop.circle.badge.exclamationmark").foregroundStyle(.orange) } } }
                Section {
                    Button { install(extensions, extraMemory) } label: {
                        Text(package.isStrata ? (older ? "Install This Version" : "Update Strata") : package.warning == nil ? "Install" : "Install Anyway").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent).listRowInsets(EdgeInsets()).listRowBackground(Color.clear).disabled(!ready).accessibilityIdentifier("sideload.install")
                } footer: {
                    Text("Connect \(StrataVPN.name) first. " + (package.isStrata ? "Your apps, data and settings stay. At the end Strata goes to the Home Screen, because iOS can't replace it while it is open; wait about 30 seconds, then open it again." : "Strata signs the app with your Apple account and refreshes it together with itself."))
                }
            }
            .navigationTitle(package.isStrata ? "Update Strata" : "Install App").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }.navigationViewStyle(.stack)
    }
}

/// Strata's own details and the packages in its folder, for going back to an older one.
private struct StrataVersionsSheet: View {
    let packages: [StrataPackage]
    let choose: (StrataPackage) -> Void
    @Environment(\.dismiss) private var dismiss
    private let signing = StrataInstallSigning.current
    var body: some View {
        NavigationView {
            Form {
                Section {
                    StrataDetailRow("Installed", StrataVersion.display)
                    StrataDetailRow("Works until", StrataRefreshExpiry.installedExpiry()?.formatted(date: .abbreviated, time: .shortened) ?? "Unknown")
                    StrataDetailRow("Team", signing.teamName ?? "Unknown")
                    StrataDetailRow("Extra memory", signing.increasedMemory ? "Included" : "Not in this signature")
                }
                Section {
                    ForEach(packages, id: \.file) { package in
                        Button { choose(package) } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) { Text("Strata \(package.strataVersion)").foregroundStyle(.primary); Text(package.file.lastPathComponent).font(.caption).foregroundStyle(.secondary) }
                                Spacer(); Text(package.strataRevision == StrataVersion.revision ? "Installed" : "Install").font(.subheadline).foregroundStyle(package.strataRevision == StrataVersion.revision ? Color.secondary : Color.accentColor)
                            }
                        }
                    }
                    if packages.isEmpty { Text("None").foregroundStyle(.secondary) }
                } header: { Text("Versions on this iPhone") } footer: { Text("Strata packages in Strata's own folder in Files are listed here. For one that is somewhere else, use the + on the page before.") }
            }
            .navigationTitle("Strata").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }.navigationViewStyle(.stack)
    }
}

private struct StrataSideloadedAppSheet: View {
    let id: String
    let delete: () -> Void
    @ObservedObject private var store = StrataHomeScreenApps.shared
    @ObservedObject private var account = StrataAppleAccount.shared
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationView {
            Form {
                if let app = store.apps.first(where: { $0.id == id }) {
                    Section {
                        StrataSideloadRow(icon: StrataPhoneApps.savedIcon(for: app.id, name: app.name), name: app.name, detail: app.version, caption: nil, problem: app.problem) { EmptyView() }
                        StrataDetailRow("Works until", app.expires?.formatted(date: .abbreviated, time: .shortened) ?? "Unknown")
                        StrataDetailRow("Extra memory", StrataProfile(data: app.profile)?.entitlements["com.apple.developer.kernel.increased-memory-limit"] == nil ? "Off" : "On")
                        VStack(alignment: .leading, spacing: 2) { Text("App ID"); Text(app.id).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled) }
                    }
                    Section {
                        Button("Remove from List") { store.forget(id); dismiss() }
                        if !store.missing.contains(id) { Button("Delete App…", role: .destructive) { delete() }.disabled(account.refreshing) }
                    } footer: { Text("Removing it only stops Strata from refreshing it; the app stays until its signature expires. To update an app, install its newer package with +: its data stays.") }
                }
            }
            .navigationTitle("App Info").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }.navigationViewStyle(.stack)
    }
}

private struct StrataDetailRow: View {
    let title: String, value: String
    init(_ title: String, _ value: String) { self.title = title; self.value = value }
    var body: some View { HStack { Text(title); Spacer(minLength: 12); Text(value).foregroundStyle(.secondary).multilineTextAlignment(.trailing) } }
}
