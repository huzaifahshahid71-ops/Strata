import SwiftUI
import Security

// MARK: - Providers

/// Strata Forge: AI-assisted debugging with the user's own provider accounts. Strata talks to each provider's
/// HTTP API with an API key the user enters; keys live in this iPhone's Keychain, never in builds or game files.
/// Consumer chat subscriptions (Claude Pro, ChatGPT Plus…) usually don't include API access; the provider's
/// console issues API keys.
enum StrataForgeProvider: String, CaseIterable, Identifiable, Codable {
    case anthropic, openai, gemini, deepseek
    var id: String { rawValue }
    var name: String {
        switch self { case .anthropic: "Claude (Anthropic)"; case .openai: "OpenAI"; case .gemini: "Gemini (Google)"; case .deepseek: "DeepSeek" }
    }
    var defaultModel: String {
        switch self { case .anthropic: "claude-opus-5-5"; case .openai: "gpt-5"; case .gemini: "gemini-2.5-pro"; case .deepseek: "deepseek-chat" }
    }
    var keyHelp: String {
        switch self {
        case .anthropic: "Create a key at platform.claude.com → API Keys."
        case .openai: "Create a key at platform.openai.com → API keys."
        case .gemini: "Create a key in Google AI Studio."
        case .deepseek: "Create a key at platform.deepseek.com."
        }
    }
}

enum StrataForgeKeychain {
    private static let service = "com.strata.forge"
    static func key(_ provider: StrataForgeProvider) -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: provider.rawValue,
                                    kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
    static func set(_ value: String?, for provider: StrataForgeProvider) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: provider.rawValue]
        SecItemDelete(base as CFDictionary)
        guard let value, !value.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }
}

/// The answer every provider is asked for, so the rest of Forge doesn't depend on which agent answered.
struct StrataForgeAnalysis: Codable {
    struct Patch: Codable, Identifiable, Hashable { var id: String { path }; let path: String; let description: String; let new_content: String }
    let summary: String
    let causes: [String]
    let patches: [Patch]
}

enum StrataForgeClient {
    static let schema: [String: Any] = [
        "type": "object", "additionalProperties": false, "required": ["summary", "causes", "patches"],
        "properties": [
            "summary": ["type": "string"],
            "causes": ["type": "array", "items": ["type": "string"]],
            "patches": ["type": "array", "items": ["type": "object", "additionalProperties": false, "required": ["path", "description", "new_content"],
                                                   "properties": ["path": ["type": "string"], "description": ["type": "string"], "new_content": ["type": "string"]]]],
        ],
    ]

    /// Sends one request and returns the model's text. Retries rate limits, overload and server errors twice.
    static func complete(provider: StrataForgeProvider, model: String, system: String, user: String, wantJSON: Bool) async throws -> String {
        guard let key = StrataForgeKeychain.key(provider), !key.isEmpty else { throw StrataAddonError("Add an API key for \(provider.name) first.") }
        var request: URLRequest
        var body: [String: Any]
        switch provider {
        case .anthropic:
            request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
            request.setValue(key, forHTTPHeaderField: "x-api-key")
            request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
            request.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
            var output: [String: Any] = ["effort": "high"]
            if wantJSON { output["format"] = ["type": "json_schema", "schema": schema] }
            body = ["model": model, "max_tokens": 16000, "system": system, "messages": [["role": "user", "content": user]],
                    "output_config": output, "fallbacks": "default"]
        case .openai, .deepseek:
            let url = provider == .openai ? "https://api.openai.com/v1/chat/completions" : "https://api.deepseek.com/chat/completions"
            request = URLRequest(url: URL(string: url)!)
            request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
            body = ["model": model, "messages": [["role": "system", "content": system], ["role": "user", "content": user]]]
            if wantJSON { body["response_format"] = ["type": "json_object"] }
        case .gemini:
            let name = model.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? model
            request = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(name):generateContent")!)
            request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
            body = ["systemInstruction": ["parts": [["text": system]]], "contents": [["role": "user", "parts": [["text": user]]]]]
            if wantJSON { body["generationConfig"] = ["responseMimeType": "application/json"] }
        }
        request.httpMethod = "POST"
        request.timeoutInterval = 600
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        var attempt = 0
        while true {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if [408, 409, 429, 500, 502, 503, 504, 529].contains(status) && attempt < 2 {
                attempt += 1
                let wait = Double((response as? HTTPURLResponse)?.value(forHTTPHeaderField: "retry-after") ?? "") ?? Double(2 << attempt)
                try await Task.sleep(nanoseconds: UInt64(min(wait, 30) * 1_000_000_000))
                continue
            }
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            guard (200..<300).contains(status) else {
                let message = ((json["error"] as? [String: Any])?["message"] as? String) ?? String(data: data.prefix(400), encoding: .utf8) ?? ""
                switch status {
                case 401, 403: throw StrataAddonError("\(provider.name) rejected the API key (\(status)). \(message)")
                case 402: throw StrataAddonError("\(provider.name) reports a billing problem (402). \(message)")
                case 429: throw StrataAddonError("\(provider.name) rate limit reached. Try again later. \(message)")
                default: throw StrataAddonError("\(provider.name) returned \(status). \(message)")
                }
            }
            switch provider {
            case .anthropic:
                if json["stop_reason"] as? String == "refusal" { throw StrataAddonError("Claude declined this request.") }
                let text = (json["content"] as? [[String: Any]] ?? []).filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
                if json["stop_reason"] as? String == "max_tokens" && text.isEmpty { throw StrataAddonError("The answer was cut off. Try with fewer diagnostics.") }
                return text
            case .openai, .deepseek:
                return (((json["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any])?["content"] as? String) ?? ""
            case .gemini:
                let parts = (((json["candidates"] as? [[String: Any]])?.first?["content"] as? [String: Any])?["parts"] as? [[String: Any]]) ?? []
                return parts.compactMap { $0["text"] as? String }.joined()
            }
        }
    }

    static func decodeAnalysis(_ text: String) throws -> StrataForgeAnalysis {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}") else { throw StrataAddonError("The agent's answer had no JSON.") }
        return try JSONDecoder().decode(StrataForgeAnalysis.self, from: Data(text[start...end].utf8))
    }
}

// MARK: - Diagnostics, patches and history

struct StrataForgeFile: Identifiable, Hashable { var id: String { relative }; let relative: String; let url: URL; let size: Int; let included: Int }

@MainActor final class StrataForge: ObservableObject {
    static let shared = StrataForge()
    static let editableExtensions: Set<String> = ["txt", "tsv", "cfg", "ini", "json", "settings", "config", "toml", "yaml", "yml"]
    static let readableExtensions: Set<String> = editableExtensions.union(["log", "plist", "md", "csv"])
    static let perFileLimit = 48_000

    @Published var primary = LCUtils.appGroupUserDefault.string(forKey: "StrataForgePrimary") ?? StrataForgeProvider.anthropic.rawValue {
        didSet { LCUtils.appGroupUserDefault.set(primary, forKey: "StrataForgePrimary") }
    }
    @Published var reviewer = LCUtils.appGroupUserDefault.string(forKey: "StrataForgeReviewer") ?? "" {
        didSet { LCUtils.appGroupUserDefault.set(reviewer, forKey: "StrataForgeReviewer") }
    }
    @Published var target: StrataAddonManifest? = StrataAddonCatalog.all.first { $0.isBuilder }
    @Published var problem = ""
    @Published private(set) var files: [StrataForgeFile] = []
    @Published var selected: Set<String> = []
    @Published private(set) var busy = false
    @Published var status = ""
    @Published private(set) var analysis: StrataForgeAnalysis?
    @Published private(set) var review: String?
    @Published private(set) var history: [URL] = []

    func model(for provider: StrataForgeProvider) -> String {
        LCUtils.appGroupUserDefault.string(forKey: "StrataForgeModel." + provider.rawValue).flatMap { $0.isEmpty ? nil : $0 } ?? provider.defaultModel
    }
    var documents: URL? { target.flatMap { StrataAddonManager.shared.documents(of: $0) } }
    var historyRoot: URL { LCPath.docPath.appendingPathComponent("StrataForge/History", isDirectory: true) }

    func scan() {
        guard let documents else { files = []; return }
        var found: [StrataForgeFile] = []
        let fm = FileManager.default
        let roots = [documents, documents.appendingPathComponent(".diag"), documents.appendingPathComponent("games")]
        for root in roots {
            guard let walker = fm.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) else { continue }
            for case let url as URL in walker {
                if walker.level > 3 { walker.skipDescendants(); continue }
                let name = url.lastPathComponent
                if ["extract", "shaders", "Exports", "DmGameProbe.framework"].contains(name) { walker.skipDescendants(); continue }
                guard Self.readableExtensions.contains(url.pathExtension.lowercased()) || name == "env.txt",
                      let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), values.isRegularFile == true else { continue }
                let size = values.fileSize ?? 0
                let relative = String(url.path.dropFirst(documents.path.count + 1))
                if name == "prod.keys" || relative.lowercased().contains("key") || name.hasSuffix(".p12") { continue }   // never send keys
                found.append(StrataForgeFile(relative: relative, url: url, size: size, included: min(size, Self.perFileLimit)))
            }
        }
        files = Array(Set(found)).sorted { $0.relative < $1.relative }
        if selected.isEmpty { selected = Set(files.filter { $0.url.pathExtension == "log" || $0.relative.hasPrefix(".diag") }.prefix(8).map(\.relative)) }
        loadHistory()
    }

    private func diagnosticsText() -> String {
        var parts: [String] = []
        parts.append("Device: \(UIDevice.current.model), iOS \(UIDevice.current.systemVersion). Strata \(StrataVersion.display).")
        if let target { parts.append("Tool: \(target.name) \(StrataAddonManager.shared.installedVersion(target) ?? "")") }
        if let jit = try? String(contentsOf: LiveBoardBuiltInJIT.pairingURL.deletingLastPathComponent().appendingPathComponent("last-status.json"), encoding: .utf8) {
            parts.append("=== Strata JIT last status\n" + jit.prefix(4000))
        }
        for file in files where selected.contains(file.relative) {
            guard let data = try? Data(contentsOf: file.url) else { continue }
            let tail = data.suffix(Self.perFileLimit)
            let note = data.count > Self.perFileLimit ? " (last \(Self.perFileLimit) of \(data.count) bytes)" : ""
            parts.append("=== \(file.relative)\(note)\n" + (String(data: tail, encoding: .utf8) ?? "<not text>"))
        }
        return parts.joined(separator: "\n\n")
    }

    func analyze() {
        guard !busy, let provider = StrataForgeProvider(rawValue: primary) else { return }
        guard documents != nil else { status = "Install and open the tool first."; return }
        busy = true; analysis = nil; review = nil; status = "Sending diagnostics to \(provider.name)…"
        let editable = files.filter { Self.editableExtensions.contains($0.url.pathExtension.lowercased()) || $0.url.lastPathComponent == "env.txt" }.map(\.relative)
        let system = """
        You debug Nintendo Switch games that a user built into native iOS games with an on-device builder (nxnative engine), running inside Strata on their own iPhone from their own game dumps.
        Find the most likely causes from the diagnostics. Propose patches only to these files, giving each file's complete new content: \(editable.joined(separator: ", ")).
        Never propose changes to keys, certificates or game data. If no file change would help, return an empty patches list and explain what the user should try.
        Reply as JSON with keys summary (string), causes (array of strings) and patches (array of {path, description, new_content}).
        """
        let user = "Problem described by the user:\n\(problem.isEmpty ? "(none given)" : problem)\n\nDiagnostics:\n\(diagnosticsText())"
        let reviewerProvider = StrataForgeProvider(rawValue: reviewer)
        Task {
            defer { busy = false }
            do {
                let text = try await StrataForgeClient.complete(provider: provider, model: model(for: provider), system: system, user: user, wantJSON: true)
                var result = try StrataForgeClient.decodeAnalysis(text)
                result = StrataForgeAnalysis(summary: result.summary, causes: result.causes, patches: result.patches.filter { editable.contains($0.path) })
                analysis = result
                status = "\(provider.name) answered with \(result.patches.count) proposed change\(result.patches.count == 1 ? "" : "s")."
                if let reviewerProvider, reviewerProvider != provider {
                    status += " Asking \(reviewerProvider.name) to review…"
                    let proposal = String(data: (try? JSONEncoder().encode(result)) ?? Data(), encoding: .utf8) ?? ""
                    review = try await StrataForgeClient.complete(provider: reviewerProvider, model: model(for: reviewerProvider),
                        system: "You review another agent's diagnosis and proposed file changes for a game built with nxnative on iOS. Say briefly whether each change is safe and likely to help, and point out any risk. Plain text.",
                        user: "Diagnostics:\n\(diagnosticsText())\n\nProposal:\n\(proposal)", wantJSON: false)
                    status = "Review by \(reviewerProvider.name) is below."
                }
            } catch { status = error.localizedDescription }
        }
    }

    /// Applies one approved patch: the current file is saved in Forge's history first, so it can be rolled back.
    func apply(_ patch: StrataForgeAnalysis.Patch) {
        guard let documents else { return }
        let destination = documents.appendingPathComponent(patch.path)
        guard destination.standardizedFileURL.path.hasPrefix(documents.standardizedFileURL.path + "/") else { status = "Refused a path outside the tool's Documents."; return }
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let entry = historyRoot.appendingPathComponent(stamp, isDirectory: true)
        do {
            let fm = FileManager.default
            try fm.createDirectory(at: entry, withIntermediateDirectories: true)
            let meta: [String: String] = ["path": patch.path, "description": patch.description, "tool": target?.id ?? "", "existed": fm.fileExists(atPath: destination.path) ? "1" : "0"]
            try JSONSerialization.data(withJSONObject: meta).write(to: entry.appendingPathComponent("meta.json"))
            if fm.fileExists(atPath: destination.path) { try fm.copyItem(at: destination, to: entry.appendingPathComponent("before")) }
            try Data(patch.new_content.utf8).write(to: entry.appendingPathComponent("after"))
            try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(patch.new_content.utf8).write(to: destination, options: .atomic)
            status = "Applied to \(patch.path). Rebuild or relaunch the game in the tool, then come back and analyze again to compare."
            loadHistory()
        } catch { status = error.localizedDescription }
    }

    func rollback(_ entry: URL) {
        guard let documents,
              let meta = (try? JSONSerialization.jsonObject(with: Data(contentsOf: entry.appendingPathComponent("meta.json")))) as? [String: String],
              let path = meta["path"] else { return }
        let destination = documents.appendingPathComponent(path)
        do {
            let before = entry.appendingPathComponent("before")
            if FileManager.default.fileExists(atPath: before.path) {
                try Data(contentsOf: before).write(to: destination, options: .atomic)
            } else { try? FileManager.default.removeItem(at: destination) }
            try FileManager.default.removeItem(at: entry)
            status = "Rolled back \(path)."
            loadHistory()
        } catch { status = error.localizedDescription }
    }

    func loadHistory() {
        history = ((try? FileManager.default.contentsOfDirectory(at: historyRoot, includingPropertiesForKeys: nil)) ?? []).sorted { $0.lastPathComponent > $1.lastPathComponent }
    }
}

// MARK: - Views

struct StrataForgeView: View {
    @ObservedObject private var forge = StrataForge.shared
    @State private var keyInputs: [StrataForgeProvider: String] = [:]
    @State private var preview: StrataForgeAnalysis.Patch?
    private var builders: [StrataAddonManifest] { StrataAddonCatalog.all.filter { $0.isBuilder && StrataAddonManager.shared.installedVersion($0) != nil } }

    var body: some View {
        Form {
            Section {
                Text("Forge sends the diagnostics you choose to an AI provider with your own API key, shows what it finds and the file changes it proposes. Nothing changes until you approve a change, and every change can be rolled back.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Section("Agents") {
                Picker("Primary", selection: $forge.primary) { ForEach(StrataForgeProvider.allCases) { Text($0.name).tag($0.rawValue) } }
                Picker("Reviewer", selection: $forge.reviewer) {
                    Text("None").tag("")
                    ForEach(StrataForgeProvider.allCases) { Text($0.name).tag($0.rawValue) }
                }
                NavigationLink("API keys and models") { providers }
            }
            Section {
                if builders.isEmpty {
                    Text("Install Switch Builder or NusaNX from Addons first.").foregroundStyle(.secondary)
                } else {
                    Picker("Tool", selection: Binding(get: { forge.target?.id ?? "" }, set: { id in forge.target = builders.first { $0.id == id }; forge.selected = []; forge.scan() })) {
                        ForEach(builders) { Text($0.name).tag($0.id) }
                    }
                }
                TextField("What goes wrong? (e.g. black screen after the logo)", text: $forge.problem)
            } header: { Text("Problem") }
            Section {
                ForEach(forge.files) { file in
                    Toggle(isOn: Binding(get: { forge.selected.contains(file.relative) }, set: { on in if on { forge.selected.insert(file.relative) } else { forge.selected.remove(file.relative) } })) {
                        VStack(alignment: .leading) {
                            Text(file.relative).font(.footnote).lineLimit(2)
                            Text(file.size > file.included ? "Last \(ByteCountFormatter.string(fromByteCount: Int64(file.included), countStyle: .file)) of \(ByteCountFormatter.string(fromByteCount: Int64(file.size), countStyle: .file))" : ByteCountFormatter.string(fromByteCount: Int64(file.size), countStyle: .file))
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
                Button { forge.scan() } label: { Label("Look again", systemImage: "arrow.clockwise") }
            } header: { Text("Diagnostics to send") } footer: {
                Text("Only the files you tick are sent, plus Strata's JIT status and device model. prod.keys, certificates and game data are never sent. Long logs send their last part, as shown.")
            }
            Section {
                Button { forge.analyze() } label: { Label("Analyze", systemImage: "sparkles") }.disabled(forge.busy).accessibilityIdentifier("forge.analyze")
                if forge.busy { ProgressView() }
                if !forge.status.isEmpty { Text(forge.status).font(.footnote).textSelection(.enabled) }
            }
            if let analysis = forge.analysis {
                Section("Findings") {
                    Text(analysis.summary)
                    ForEach(analysis.causes, id: \.self) { Label($0, systemImage: "exclamationmark.magnifyingglass").font(.subheadline) }
                }
                if !analysis.patches.isEmpty {
                    Section("Proposed changes") {
                        ForEach(analysis.patches) { patch in
                            Button { preview = patch } label: {
                                VStack(alignment: .leading) { Text(patch.path).font(.headline); Text(patch.description).font(.caption).foregroundStyle(.secondary) }
                            }
                        }
                    }
                }
            }
            if let review = forge.review { Section("Reviewer") { Text(review).font(.subheadline).textSelection(.enabled) } }
            if !forge.history.isEmpty {
                Section {
                    ForEach(forge.history, id: \.self) { entry in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(historyPath(entry)).font(.footnote)
                                Text(entry.lastPathComponent).font(.caption2).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Roll back") { forge.rollback(entry) }.buttonStyle(.bordered)
                        }
                    }
                } header: { Text("Applied changes") } footer: { Text("Newest first. Rolling back restores the file as it was before that change.") }
            }
        }
        .navigationTitle("Strata Forge").navigationBarTitleDisplayMode(.inline)
        .onAppear { if forge.target == nil || !builders.contains(where: { $0.id == forge.target?.id }) { forge.target = builders.first }; forge.scan() }
        .sheet(item: $preview) { patch in StrataForgePatchPreview(patch: patch, documents: forge.documents) { forge.apply(patch); preview = nil } }
    }

    private func historyPath(_ entry: URL) -> String {
        ((try? JSONSerialization.jsonObject(with: Data(contentsOf: entry.appendingPathComponent("meta.json")))) as? [String: String])?["path"] ?? entry.lastPathComponent
    }

    private var providers: some View {
        Form {
            ForEach(StrataForgeProvider.allCases) { provider in
                Section {
                    SecureField(StrataForgeKeychain.key(provider) == nil ? "API key" : "API key saved (enter to replace)", text: Binding(get: { keyInputs[provider] ?? "" }, set: { keyInputs[provider] = $0 }))
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("Model", text: Binding(get: { LCUtils.appGroupUserDefault.string(forKey: "StrataForgeModel." + provider.rawValue) ?? provider.defaultModel },
                                                     set: { LCUtils.appGroupUserDefault.set($0, forKey: "StrataForgeModel." + provider.rawValue) }))
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    HStack {
                        Button("Save key") { StrataForgeKeychain.set(keyInputs[provider], for: provider); keyInputs[provider] = "" }.disabled((keyInputs[provider] ?? "").isEmpty)
                        Spacer()
                        if StrataForgeKeychain.key(provider) != nil { Button("Remove key", role: .destructive) { StrataForgeKeychain.set(nil, for: provider); keyInputs[provider] = "" } }
                    }.buttonStyle(.borderless)
                } header: { Text(provider.name) } footer: { Text(provider.keyHelp) }
            }
            Section { Text("Keys are stored only in this iPhone's Keychain. Claude requests ask for a safe fallback model if one is declined (Anthropic's server-side fallback).").font(.footnote) }
        }
        .navigationTitle("API Keys")
    }
}

struct StrataForgePatchPreview: View {
    let patch: StrataForgeAnalysis.Patch
    let documents: URL?
    let approve: () -> Void
    @Environment(\.dismiss) private var dismiss
    private var lines: [(String, Color)] {
        let old = documents.flatMap { try? String(contentsOf: $0.appendingPathComponent(patch.path), encoding: .utf8) } ?? ""
        let before = old.components(separatedBy: "\n"), after = patch.new_content.components(separatedBy: "\n")
        let diff = after.difference(from: before)
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in diff { switch change { case .remove(let offset, _, _): removed.insert(offset); case .insert(let offset, _, _): inserted.insert(offset) } }
        var out: [(String, Color)] = []
        var i = 0, j = 0
        while i < before.count || j < after.count {
            if i < before.count, removed.contains(i) { out.append(("- " + before[i], .red)); i += 1 }
            else if j < after.count, inserted.contains(j) { out.append(("+ " + after[j], .green)); j += 1 }
            else { if j < after.count { out.append(("  " + after[j], .secondary)) }; i += 1; j += 1 }
        }
        return out
    }
    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    Text(patch.description).font(.subheadline).padding(.bottom, 8)
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                        Text(line.0).font(.system(.caption, design: .monospaced)).foregroundStyle(line.1).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }.padding()
            }
            .navigationTitle(patch.path).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Apply") { approve() }.accessibilityIdentifier("forge.apply") }
            }
        }
    }
}
