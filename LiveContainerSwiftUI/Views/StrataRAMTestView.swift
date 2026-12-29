import SwiftUI
import UIKit

final class StrataRAMTestModel: ObservableObject {
    @Published var running = false
    @Published var status = ""
    @Published var currentBytes: UInt64 = 0
    @Published var report = ""
    @Published var compressibleFill = false
    let info = StrataRAMTester.systemInfo()
    private let tester = StrataRAMTester()

    init() {
        tester.onUpdate = { [weak self] state in
            guard let self else { return }
            self.running = state["running"] as? Bool ?? false
            self.status = state["status"] as? String ?? ""
            self.currentBytes = (state["currentBytes"] as? NSNumber)?.uint64Value ?? 0
            if let report = state["report"] as? String { self.report = report }
        }
        report = (try? String(contentsOf: StrataRAMTester.reportURL(), encoding: .utf8))?
            .components(separatedBy: "\n\n").last(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) ?? ""
    }

    func start() { report = ""; status = "Starting…"; currentBytes = 0; tester.compressibleFill = compressibleFill; tester.start() }
    func stop() { tester.stop() }

    func gb(_ key: String) -> String {
        String(format: "%.2f GB", Double((info[key] as? NSNumber)?.uint64Value ?? 0) / 1_073_741_824)
    }
}

struct StrataRAMTestView: View {
    @StateObject private var model = StrataRAMTestModel()

    var body: some View {
        Form {
            Section("This iPhone") {
                HStack { Text("Total RAM"); Spacer(); Text(model.gb("physical")).foregroundStyle(.secondary) }
                HStack { Text("GPU memory limit"); Spacer(); Text(model.gb("gpuWorkingSet")).foregroundStyle(.secondary) }
                HStack { Text("Available to Strata now"); Spacer(); Text(model.gb("strataAvailable")).foregroundStyle(.secondary) }
                Text("The GPU limit is Metal's recommended working set. The memory helper does not raise it.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section {
                if model.running {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(String(format: "%.2f GB", Double(model.currentBytes) / 1_073_741_824))
                            .font(.system(size: 44, weight: .bold, design: .rounded)).monospacedDigit()
                        Text(model.status).font(.callout)
                        ProgressView()
                    }
                    Button("Stop", role: .destructive) { model.stop() }
                } else {
                    Toggle("Compressible fill (faster, not real RAM)", isOn: $model.compressibleFill)
                    Button("Test max RAM") { model.start() }
                }
            } footer: {
                Text("Runs two tests in separate processes, so Strata itself isn't killed. A: how much memory one app process can use. B: the same, plus memory held by a helper process and shared back. Each test fills memory until iOS refuses, about 100 MB is left, or the process is killed. Close other apps first for the best result.")
            }
            if !model.report.isEmpty {
                Section("Latest result") {
                    Text(model.report).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                    Button("Copy result") { UIPasteboard.general.string = model.report }
                    Text("Every run is also added to Documents/ram-test.txt.").font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Test max RAM")
        .navigationBarTitleDisplayMode(.inline)
    }
}
