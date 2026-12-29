import Foundation
import AppIntents

// The "Refresh All Apps" actions people already use in Shortcuts. They used to start the bundled SideStore; now
// they run Strata's own refresh. Shortcuts finds them by this module's name and these type names, so neither may change.

@available(iOS 17.0, *)
public struct RefreshAllAppsWidgetIntent: AppIntent, ProgressReportingIntent {
    public static var title: LocalizedStringResource { "Refresh Apps via Widget" }
    public static var isDiscoverable: Bool { false } // Don't show in Shortcuts or Spotlight.
    public init() {}
    public func perform() async throws -> some IntentResult {
        _ = try await StrataRefreshAll.run()
        return .result()
    }
}

@available(iOS 17.0, *)
public struct RefreshAllAppsIntent: AppIntent, CustomIntentMigratedAppIntent, PredictableIntent, ProgressReportingIntent, ForegroundContinuableIntent {
    public static let intentClassName = "RefreshAllIntent"
    public static var title: LocalizedStringResource = "Refresh All Apps"
    public static var description = IntentDescription("Refreshes Strata, and with it the apps you added, so it keeps opening.")
    public init() {}
    public static var parameterSummary: some ParameterSummary { Summary("Refresh All Apps") }
    public static var predictionConfiguration: some IntentPredictionConfiguration {
        IntentPrediction { DisplayRepresentation(title: "Refresh All Apps", subtitle: "") }
    }
    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = try await StrataRefreshAll.run()
        return .result(dialog: IntentDialog(stringLiteral: message))
    }
}

@available(iOS 17.0, *)
@MainActor private enum StrataRefreshAll {
    /// Runs whenever it is asked to; the schedule only applies to "Run Strata Scheduled Refresh".
    static func run() async throws -> String {
        let defaults = UserDefaults(suiteName: LCSharedUtils.appGroupID()) ?? .standard
        guard StrataNativeRefreshLink.isAvailable() else { throw StrataRefreshAllError(message: "An added app is open in Strata. Go back to Strata's Home, then run this again.") }
        guard StrataNativeRefreshLink.isReady() else { throw StrataRefreshAllError(message: "Sign in and pair first: Strata's Settings, Apple Account & Signing.") }
        defaults.set(Date(), forKey: "StrataRefreshLastAttempt")
        let (message, failed) = await StrataNativeRefresh.run()
        defaults.set(failed ? "Refresh failed: " + message : message, forKey: "StrataRefreshStatus")
        guard !failed else { throw StrataRefreshAllError(message: message) }
        defaults.set(Date(), forKey: "StrataRefreshLastSuccess")
        return message
    }
}
@available(iOS 17.0, *)
private struct StrataRefreshAllError: LocalizedError, CustomLocalizedStringResourceConvertible {
    let message: String
    var errorDescription: String? { message }
    var localizedStringResource: LocalizedStringResource { "\(message)" }
}
