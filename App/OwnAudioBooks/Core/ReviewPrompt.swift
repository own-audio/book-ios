import Foundation

/// Whether to show the system's rating request. Only the decision: the request itself is made by
/// `RootView` when the app comes to the screen, and iOS decides whether the dialog really appears
/// (it shows it at most three times a year). Nothing is sent anywhere.
struct ReviewPrompt: Equatable {
    static let minimumDaysSinceFirstLaunch = 7
    static let minimumListeningDays = 3

    var firstLaunch: Date?
    /// Days (in the user's calendar) on which something was played, at most `minimumListeningDays`.
    var listeningDays: Int
    /// App version (CFBundleShortVersionString) of the last request, nil if never asked.
    var lastAskedVersion: String?
    var currentVersion: String
    /// No server yet: the first-run screen is showing.
    var isOnboarding: Bool

    func shouldAsk(now: Date, calendar: Calendar = .current) -> Bool {
        guard !isOnboarding, listeningDays >= Self.minimumListeningDays else { return false }
        guard let firstLaunch,
              let earliest = calendar.date(byAdding: .day, value: Self.minimumDaysSinceFirstLaunch, to: firstLaunch),
              now >= earliest else { return false }
        guard !currentVersion.isEmpty, lastAskedVersion != currentVersion else { return false }
        return true
    }
}

/// The few local values `ReviewPrompt` decides from, in the app's own UserDefaults. Never synced,
/// never sent: they only keep the rating request rare.
@MainActor
enum ReviewPromptStore {
    private static let firstLaunchKey = "reviewFirstLaunch"
    private static let listeningDaysKey = "reviewListeningDays"
    private static let lastAskedVersionKey = "reviewLastAskedVersion"

    private static var defaults: UserDefaults { .standard }
    /// UI tests start from a wiped state every run and must never meet the dialog.
    private static var isUITest: Bool { ProcessInfo.processInfo.arguments.contains("-uiTestReset") }

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    /// The first start of this install (or of the first version that knows this key).
    static func noteLaunch(now: Date = Date()) {
        guard !isUITest, defaults.object(forKey: firstLaunchKey) == nil else { return }
        defaults.set(now, forKey: firstLaunchKey)
    }

    /// Something started playing: today counts as a day of listening.
    static func noteListening(now: Date = Date(), calendar: Calendar = .current) {
        guard !isUITest else { return }
        let days = defaults.stringArray(forKey: listeningDaysKey) ?? []
        guard days.count < ReviewPrompt.minimumListeningDays else { return }
        let parts = calendar.dateComponents([.year, .month, .day], from: now)
        let today = "\(parts.year ?? 0)-\(parts.month ?? 0)-\(parts.day ?? 0)"
        guard !days.contains(today) else { return }
        defaults.set(days + [today], forKey: listeningDaysKey)
    }

    /// Whether to ask now. Asking is recorded right away, so the same version never asks twice.
    static func shouldAskNow(isOnboarding: Bool, now: Date = Date()) -> Bool {
        guard !isUITest else { return false }
        let prompt = ReviewPrompt(
            firstLaunch: defaults.object(forKey: firstLaunchKey) as? Date,
            listeningDays: defaults.stringArray(forKey: listeningDaysKey)?.count ?? 0,
            lastAskedVersion: defaults.string(forKey: lastAskedVersionKey),
            currentVersion: currentVersion,
            isOnboarding: isOnboarding
        )
        guard prompt.shouldAsk(now: now) else { return false }
        defaults.set(prompt.currentVersion, forKey: lastAskedVersionKey)
        return true
    }
}
