import SwiftUI
import Security

extension Notification.Name {
    static let strataOpenWelcome = Notification.Name("StrataOpenWelcome")
}

/// First-run setup for Strata 5.0. Every step drives the real component that does the work
/// (the Apple sign-in, the VPN, pairing, automatic refresh, the memory capability request).
/// Steps can be skipped and finished later from Settings → Run Setup Again.
enum StrataWelcomeState {
    static let completedKey = "StrataWelcomeCompleted5"
    static var completed: Bool {
        get { LCUtils.appGroupUserDefault.bool(forKey: completedKey) }
        set { LCUtils.appGroupUserDefault.set(newValue, forKey: completedKey) }
    }
}

struct StrataWelcomeView: View {
    let finish: () -> Void
    @State private var step = 0
    @State private var certificateFound = LCSharedUtils.certificatePassword() != nil
    @State private var pairingFound = FileManager.default.fileExists(atPath: LiveBoardBuiltInJIT.pairingURL.path)
    @State private var showJIT = false
    @State private var showAutomation = false
    @ObservedObject private var apple = StrataAppleAccount.shared
    @AppStorage("StrataAutoRefreshEnabled", store: LCUtils.appGroupUserDefault) private var autoRefresh = true
    @Environment(\.scenePhase) private var scenePhase

    @AppStorage("LiveBoardMode", store: LCUtils.appGroupUserDefault) private var mode = "ios"
    @AppStorage("StrataSwitcherEnabled", store: LCUtils.appGroupUserDefault) private var switcherEnabled = true
    @AppStorage("StrataSwitcherStyle", store: LCUtils.appGroupUserDefault) private var switcherStyle = "cards"
    @AppStorage("StrataSeamlessSwitching", store: LCUtils.appGroupUserDefault) private var seamless = false
    @AppStorage("StrataKeepGuestAlive", store: LCUtils.appGroupUserDefault) private var keepAlive = true
    @AppStorage("StrataResumeAfterSystemClose", store: LCUtils.appGroupUserDefault) private var reopen = false

    private let titles = ["Welcome", "Sign In", "Automatic Refresh", "JIT", "Memory", "Preferences", "Ready"]

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                progress
                Group {
                    switch step {
                    case 0: welcome
                    case 1: account
                    case 2: refresh
                    case 3: jit
                    case 4: memory
                    case 5: preferences
                    default: ready
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                footer
            }
            .navigationTitle(titles[min(step, titles.count - 1)])
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if step < titles.count - 1 { Button("Skip Setup") { complete() }.accessibilityIdentifier("welcome.skip") }
                }
            }
        }
        .navigationViewStyle(.stack)
        .strataVerificationCode()
        .onChange(of: apple.guestSerial) { _ in refreshStatus() }
        .sheet(isPresented: $showJIT, onDismiss: refreshStatus) { LiveBoardJITSetup() }
        .onChange(of: scenePhase) { phase in if phase == .active { refreshStatus() } }
        .onAppear { refreshStatus(); apple.restoreSignIn() }
        .accessibilityIdentifier("strata.welcome")
    }

    // MARK: Steps

    private var welcome: some View {
        ScrollView {
            VStack(spacing: 18) {
                Image(systemName: "square.stack.3d.up.fill").font(.system(size: 64, weight: .semibold)).foregroundStyle(.tint).padding(.top, 40)
                Text("Strata \(StrataVersion.marketing)").font(.largeTitle.bold())
                Text("Let's set Strata up. Sign in with the Apple ID you installed it with, and Strata keeps itself working: it renews its own signature and signs the apps you add. No computer or other store needed after this.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary)
                Text("You can skip any step and finish it later in Settings → Run Setup Again.").font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }.padding(24)
        }
    }

    private var account: some View {
        Form {
            if apple.signedIn {
                Section {
                    status(true, done: "Signed in: \(apple.teamName)", todo: "")
                    status(certificateFound, done: "Ready to sign the apps you add", todo: apple.busy ? "Getting Strata's certificate…" : "No certificate for added apps yet")
                    if !certificateFound && !apple.busy {
                        Button { apple.useInstalledCertificate() } label: { Label("Try again", systemImage: "arrow.clockwise") }
                    }
                } header: { Text("Apple Account") } footer: {
                    Text("Certificates, App IDs and signing out are in Settings → Apple Account & Signing.")
                }
            } else {
                StrataSignInSection()
            }
            if !apple.status.isEmpty { Section { Text(apple.status).font(.footnote).textSelection(.enabled).accessibilityIdentifier("welcome.signInStatus") } }
        }
    }

    private var refresh: some View {
        Form {
            Section {
                Toggle("Refresh automatically", isOn: $autoRefresh).accessibilityIdentifier("welcome.autoRefresh")
                    .onChange(of: autoRefresh) { _ in StrataAutoRefresh.shared.settingsChanged() }
            } footer: {
                Text("A free Apple account signs apps for 7 days. Strata renews that by itself, on Wi-Fi and on mobile data. It takes a few seconds and keeps your apps and data.")
            }
            Section {
                StrataRefreshChecklist { showAutomation = true }
            } header: { Text("Set up once") } footer: {
                Text("Go through the list and there is nothing left to do. Strata only reminds you if refreshing didn't work.")
            }
        }
        .sheet(isPresented: $showAutomation) { StrataVPNAutomationGuide {
            LCUtils.appGroupUserDefault.set(StrataAutoRefresh.shortcutName, forKey: "StrataRefreshShortcutName")
            LCUtils.appGroupUserDefault.set(true, forKey: "StrataVPNAutomationSetupConfirmed")
            showAutomation = false
        } }
    }

    private var jit: some View {
        Form {
            Section {
                status(pairingFound, done: "Pairing file ready", todo: "No pairing file yet")
                Button { showJIT = true } label: { Label(pairingFound ? "JIT settings" : "Other JIT options", systemImage: "bolt.fill") }.accessibilityIdentifier("welcome.jit")
            } header: { Text("Launch with JIT") } footer: {
                Text("Emulators and some games need JIT. Strata enables it through \(StrataVPN.name) with the pairing from the previous step. Skip this if you don't use JIT apps.")
            }
        }
    }

    private var memory: some View {
        Form {
            Section {
                NavigationLink { StrataMemorySettings() } label: { Label("Sign in and enable extra memory", systemImage: "memorychip") }.accessibilityIdentifier("welcome.memory")
            } header: { Text("Extra memory") } footer: {
                Text("Requests Apple's Increased Memory Limit for Strata with the Apple ID it was installed with. It works with free accounts; afterwards install Strata again with iloader and Keep All Extensions. The RAM bypass (debugging limit) needs a paid developer account.")
            }
        }
    }

    private var preferences: some View {
        Form {
            Section("Interface") {
                Picker("Interface", selection: $mode) {
                    ForEach(LiveBoardMode.allCases) { Label($0.title, systemImage: $0.symbol).tag($0.rawValue) }
                }.accessibilityIdentifier("welcome.interface")
            }
            Section {
                Toggle("App Switcher", isOn: $switcherEnabled).accessibilityIdentifier("welcome.switcher")
                if switcherEnabled {
                    Picker("Style", selection: $switcherStyle) { Text("Cards").tag("cards"); Text("Compact strip").tag("strip") }.pickerStyle(.segmented)
                }
            } header: { Text("Three-finger tap") } footer: { Text(switcherEnabled ? "Shows running apps and pinned apps." : "Off: the three-finger tap goes to the app.") }
            Section {
                Toggle("Keep running app alive", isOn: $keepAlive)
                Toggle("Reopen app after iOS closes it", isOn: $reopen)
                Toggle("Seamless app switching", isOn: $seamless)
            } header: { Text("Background and multitasking") } footer: {
                Text("Keep alive plays silent audio so a game isn't suspended while you're away (music apps keep their own audio and controls). Seamless switching runs each app in its own full-screen process; leave it off if an app misbehaves.")
            }
        }
    }

    private var ready: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Image(systemName: "checkmark.seal.fill").font(.system(size: 56)).foregroundStyle(.green).frame(maxWidth: .infinity).padding(.top, 30)
                Text("Strata is ready").font(.title.bold()).frame(maxWidth: .infinity)
                status(apple.signedIn, done: "Signed in", todo: "Not signed in: Strata can't refresh itself")
                status(certificateFound, done: "Ready to sign the apps you add", todo: "No certificate for added apps yet")
                status(pairingFound, done: "Paired for refresh and JIT", todo: "Not paired: Strata can't refresh itself")
                Text("Anything left can be finished in Settings → Run Setup Again.").font(.footnote).foregroundStyle(.secondary)
            }.padding(24)
        }
    }

    // MARK: Parts

    private var progress: some View {
        HStack(spacing: 4) {
            ForEach(0..<titles.count, id: \.self) { index in
                Capsule().fill(index <= step ? Color.accentColor : Color.secondary.opacity(0.25)).frame(height: 4)
            }
        }.padding(.horizontal, 16).padding(.vertical, 8)
    }

    private var footer: some View {
        HStack {
            if step > 0 { Button("Back") { withAnimation { step -= 1 } }.accessibilityIdentifier("welcome.back") }
            Spacer()
            Button(step == titles.count - 1 ? "Start Using Strata" : (step == 0 ? "Get Started" : "Continue")) {
                if step == titles.count - 1 { complete() } else { withAnimation { step += 1 } }
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("welcome.next")
        }
        .padding(16)
        .background(.bar)
    }

    private func status(_ ok: Bool, done: String, todo: String) -> some View {
        Label(ok ? done : todo, systemImage: ok ? "checkmark.circle.fill" : "circle.dashed").foregroundStyle(ok ? Color.green : Color.secondary)
    }

    private func refreshStatus() {
        certificateFound = LCSharedUtils.certificatePassword() != nil
        pairingFound = FileManager.default.fileExists(atPath: LiveBoardBuiltInJIT.pairingURL.path)
    }

    private func complete() {
        StrataWelcomeState.completed = true
        StrataAutoRefresh.shared.settingsChanged()
        finish()
    }
}
