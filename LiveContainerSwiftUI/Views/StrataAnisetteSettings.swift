import SwiftUI

extension StrataAnisette {
    /// Where a new sign-in gets its data. A saved sign-in keeps the source it was made with.
    enum Source: String, CaseIterable { case automatic, iPhone, server }
    static let sourceKey = "StrataAnisetteSource", othersKey = "StrataAnisetteTryOthers", serverKey = "StrataAnisetteServer"
    static var source: Source {
        let defaults = LCUtils.appGroupUserDefault
        if let value = defaults.string(forKey: sourceKey).flatMap(Source.init) { return value }
        return defaults.object(forKey: "StrataOnDeviceSignIn") as? Bool ?? true ? .automatic : .server   // the switch until r85
    }
    static var triesOthers: Bool { LCUtils.appGroupUserDefault.object(forKey: othersKey) as? Bool ?? true }
    static var server: String { LCUtils.appGroupUserDefault.string(forKey: serverKey).flatMap(address)?.absoluteString ?? defaultServer }

    /// A server's address as it was typed. Without encryption only for one in the own network.
    static func address(_ text: String) -> URL? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        if !text.isEmpty, !text.contains("://") { text = "https://" + text }
        guard let url = URL(string: text), let host = url.host, !host.isEmpty, url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else { return nil }
        if url.scheme == "https" { return url }
        return url.scheme == "http" && isLocal(host) ? url : nil
    }
    private static func isLocal(_ host: String) -> Bool {
        if host == "localhost" || host.hasSuffix(".local") { return true }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false).map { UInt8($0) }
        guard parts.count == 4, let a = parts[0], let b = parts[1], parts[2] != nil, parts[3] != nil else { return false }
        return a == 10 || a == 127 || (a == 172 && (16...31).contains(b)) || (a == 192 && b == 168) || (a == 169 && b == 254)
    }
    /// Asks the server how it describes itself. Apple isn't involved, so this can be done as often as you like.
    static func check(_ server: String) async -> (works: Bool, text: String) {
        guard let url = address(server) else { return (false, "Not a usable address") }
        var request = URLRequest(url: url.appendingPathComponent("v3").appendingPathComponent("client_info"), timeoutInterval: 8)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let start = Date()
        do {
            let (data, reply) = try await URLSession.shared.data(for: request)
            let code = (reply as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200 else { return (false, "Answers with an error (\(code))") }
            guard let info = try? JSONSerialization.jsonObject(with: data) as? [String: Any], info["client_info"] is String else { return (false, "Isn't an anisette v3 server") }
            return (true, "Works, \(Int(-start.timeIntervalSinceNow * 1000)) ms")
        } catch { return (false, "Doesn't answer") }
    }
}

/// What this iPhone calls itself when it registers with Apple as a computer.
struct StrataAnisetteIdentity: Equatable {
    /// Without a serial number, every new computer gets its own.
    var clientInfo: String, serial: String, userAgent: String
    static let standard = StrataAnisetteIdentity(clientInfo: StrataOnDeviceAnisette.clientInfo, serial: "", userAgent: StrataOnDeviceAnisette.userAgent)
    private static let key = "StrataAnisetteIdentity", renewKey = "StrataAnisetteRenewIdentity"
    static var current: StrataAnisetteIdentity {
        guard let saved = LCUtils.appGroupUserDefault.dictionary(forKey: key) as? [String: String], let info = saved["clientInfo"], let serial = saved["serial"], let agent = saved["userAgent"] else { return standard }
        return StrataAnisetteIdentity(clientInfo: info, serial: serial == StrataOnDeviceAnisette.sharedSerial ? "" : serial, userAgent: agent)
    }
    func save() {
        if self == .standard { LCUtils.appGroupUserDefault.removeObject(forKey: Self.key) }
        else { LCUtils.appGroupUserDefault.set(["clientInfo": clientInfo, "serial": serial, "userAgent": userAgent], forKey: Self.key) }
    }
    /// The next new sign-in registers another one, also when nothing else changed.
    static var renew: Bool {
        get { LCUtils.appGroupUserDefault.bool(forKey: renewKey) }
        set { if newValue { LCUtils.appGroupUserDefault.set(true, forKey: renewKey) } else { LCUtils.appGroupUserDefault.removeObject(forKey: renewKey) } }
    }
    /// What is wrong with it, or nil. These values become HTTP headers.
    var problem: String? {
        for value in [clientInfo, userAgent] + (serial.isEmpty ? [] : [serial]) where value.isEmpty || value.count > 200 || !value.unicodeScalars.allSatisfy({ (32...126).contains($0.value) }) {
            return "Fill in the computer and the user agent, with plain letters, digits and signs only."
        }
        if clientInfo.range(of: "^<[^<>;]+> <[^<>;]+;[^<>;]+;[^<>;]+> <[^<>]+>$", options: .regularExpression) == nil {
            return "The computer has to look like <model> <system;version;build> <program>."
        }
        if clientInfo.contains("<macOS;") { return "Apple refuses computers whose system is written “macOS”. Write “Mac OS X”." }
        if serial == StrataOnDeviceAnisette.sharedSerial { return "Apple refuses this serial number. Leave it empty and Strata makes its own." }
        if !serial.isEmpty, serial.range(of: "^[A-Z0-9]{8,14}$", options: .regularExpression) == nil { return "The serial number has 8 to 14 capital letters and digits." }
        return nil
    }
}

struct StrataAnisetteSettingsView: View {
    @ObservedObject private var account = StrataAppleAccount.shared
    @State private var source = StrataAnisette.source
    @State private var server = StrataAnisette.server
    @State private var custom = ""
    @State private var others = StrataAnisette.triesOthers
    @State private var checks: [String: (works: Bool, text: String)] = [:]
    @State private var checking = false
    @State private var draft = StrataAnisetteIdentity.current
    @State private var note = ""
    @State private var renew = StrataAnisetteIdentity.renew
    var body: some View {
        Form {
            Section {
                Picker("Source", selection: $source) {
                    Text("Automatic").tag(StrataAnisette.Source.automatic)
                    Text("Only this iPhone").tag(StrataAnisette.Source.iPhone)
                    Text("Server").tag(StrataAnisette.Source.server)
                }.pickerStyle(.inline).labelsHidden().accessibilityIdentifier("anisette.source")
                if !account.route.isEmpty { HStack { Text("Your sign-in uses"); Spacer(); Text(StrataAnisette.name(account.route)).foregroundStyle(.secondary) } }
            } header: { Text("Get the data from") } footer: {
                Text("Apple's sign-in needs data that describes a computer (anisette). Automatic makes it on this iPhone and asks a server only if Apple refuses that. Leave it there unless signing in fails.\n\nChanges here count from the next sign-in: sign out and in again to use them. A server never gets your Apple ID or password.")
            }
            if source != .iPhone { servers }
            if source != .server { identity }
        }
        .alert("Sign-in Data", isPresented: Binding(get: { !note.isEmpty }, set: { if !$0 { note = "" } })) { Button("OK") {} } message: { Text(note) }
        .navigationTitle("Sign-in Data").navigationBarTitleDisplayMode(.inline)
        .onAppear { if !StrataAnisette.fallbacks.contains(server) { custom = server } }
        .onChange(of: source) { LCUtils.appGroupUserDefault.set($0.rawValue, forKey: StrataAnisette.sourceKey) }
        .onChange(of: others) { LCUtils.appGroupUserDefault.set($0, forKey: StrataAnisette.othersKey) }
    }

    private var servers: some View {
        Section {
            ForEach(StrataAnisette.fallbacks, id: \.self) { choice($0) }
            if !StrataAnisette.fallbacks.contains(server) { choice(server) }
            HStack {
                TextField("Your own server", text: $custom).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL).onSubmit { addCustom() }
                    .accessibilityIdentifier("anisette.custom")
                Button("Use") { addCustom() }.disabled(custom.trimmingCharacters(in: .whitespaces).isEmpty).buttonStyle(.borderless).accessibilityIdentifier("anisette.useCustom")
            }
            Button { check() } label: { HStack { Label("Check the servers", systemImage: "wifi"); if checking { Spacer(); ProgressView() } } }
                .disabled(checking).accessibilityIdentifier("anisette.check")
            Toggle("Try the others if it doesn't answer", isOn: $others).accessibilityIdentifier("anisette.others")
        } header: { Text(source == .automatic ? "Backup server" : "Server") } footer: {
            Text(verbatim: "Works with anisette v3 servers. Your own needs https, or http with an address in your network, such as http://192.168.1.20:6969.")
        }
    }
    private func choice(_ address: String) -> some View {
        Button { use(address) } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(StrataAnisette.name(address)).foregroundColor(.primary)
                    if let result = checks[address] { Text(result.text).font(.caption).foregroundStyle(result.works ? Color.green : Color.orange) }
                }
                Spacer()
                if address == server { Image(systemName: "checkmark").foregroundColor(.accentColor) }
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(address == server ? .isSelected : [])
    }
    private func use(_ address: String) {
        server = address; LCUtils.appGroupUserDefault.set(address, forKey: StrataAnisette.serverKey)
    }
    private func addCustom() {
        guard let url = StrataAnisette.address(custom) else {
            note = "That isn't a usable server address. It needs https, or http with an address in your own network."
            return
        }
        note = ""; custom = url.absoluteString; use(url.absoluteString)
        Task { checks[url.absoluteString] = await StrataAnisette.check(url.absoluteString) }
    }
    private func check() {
        checking = true
        let list = StrataAnisette.fallbacks + (StrataAnisette.fallbacks.contains(server) ? [] : [server])
        Task {
            await withTaskGroup(of: (String, (works: Bool, text: String)).self) { group in
                for address in list { group.addTask { (address, await StrataAnisette.check(address)) } }
                for await (address, result) in group { checks[address] = result }
            }
            checking = false
        }
    }

    private var identity: some View {
        Group {
            Section {
                field("Computer", $draft.clientInfo, "anisette.clientInfo")
                field("Serial number", $draft.serial, "anisette.serial", empty: "Automatic: a new one for each computer")
                field("User agent", $draft.userAgent, "anisette.userAgent")
                Button("Save") {
                    if let problem = draft.problem { note = problem; return }
                    draft.save(); note = "Saved. The next sign-in registers this computer with Apple."
                }.disabled(draft == .current).accessibilityIdentifier("anisette.save")
                Button("Restore the defaults") { draft = .standard; draft.save(); note = "Strata's own values are back." }
                    .disabled(draft == .standard && StrataAnisetteIdentity.current == .standard).accessibilityIdentifier("anisette.defaults")
            } header: { Text("The computer this iPhone stands for") } footer: {
                Text("For experts. The defaults are the ones Apple accepts today; others may make signing in fail.")
            }
            Section {
                Toggle("Make a new identity at the next sign-in", isOn: $renew).accessibilityIdentifier("anisette.renew")
                    .onChange(of: renew) { StrataAnisetteIdentity.renew = $0 }
            } footer: {
                Text("If Apple keeps refusing the data made here. It gets its own serial number, and Apple sees another new Mac on your account. Don't do it over and over: too many attempts can get an Apple ID locked.")
            }
        }
    }
    private func field(_ title: String, _ text: Binding<String>, _ identifier: String, empty: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            TextField(empty ?? title, text: text).textInputAutocapitalization(.never).autocorrectionDisabled().font(.footnote.monospaced()).accessibilityIdentifier(identifier)
        }
    }
}
