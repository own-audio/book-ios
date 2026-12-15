import Foundation
import Testing

@testable import OwnAudioBooks

/// When the app may show the system's rating request.
@Suite("Rating request")
struct ReviewPromptTests {
    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Prague")!
        return calendar
    }

    /// Monday 2 November 2026, 9:00 in Prague.
    private static let installed = calendar.date(from: DateComponents(year: 2026, month: 11, day: 2, hour: 9))!

    private static func later(days: Int, hours: Int = 0) -> Date {
        calendar.date(byAdding: DateComponents(day: days, hour: hours), to: installed)!
    }

    private func prompt(firstLaunch: Date? = installed, listeningDays: Int = 3, lastAsked: String? = nil,
                        version: String = "1.0.6", onboarding: Bool = false) -> ReviewPrompt {
        ReviewPrompt(firstLaunch: firstLaunch, listeningDays: listeningDays, lastAskedVersion: lastAsked,
                     currentVersion: version, isOnboarding: onboarding)
    }

    @Test func asksAfterAWeekWithThreeDaysOfListening() {
        #expect(prompt().shouldAsk(now: Self.later(days: 8), calendar: Self.calendar))
    }

    @Test func notBeforeAWeek() {
        #expect(!prompt().shouldAsk(now: Self.later(days: 6, hours: 23), calendar: Self.calendar))
        #expect(prompt().shouldAsk(now: Self.later(days: 7), calendar: Self.calendar))
    }

    @Test func notWithoutThreeDaysOfListening() {
        #expect(!prompt(listeningDays: 2).shouldAsk(now: Self.later(days: 30), calendar: Self.calendar))
        #expect(!prompt(listeningDays: 0).shouldAsk(now: Self.later(days: 30), calendar: Self.calendar))
    }

    @Test func notWithoutAKnownFirstLaunch() {
        #expect(!prompt(firstLaunch: nil).shouldAsk(now: Self.later(days: 30), calendar: Self.calendar))
    }

    @Test func neverOnTheFirstRunScreen() {
        #expect(!prompt(onboarding: true).shouldAsk(now: Self.later(days: 30), calendar: Self.calendar))
    }

    @Test func oncePerVersion() {
        #expect(!prompt(lastAsked: "1.0.6").shouldAsk(now: Self.later(days: 30), calendar: Self.calendar))
        #expect(prompt(lastAsked: "1.0.5").shouldAsk(now: Self.later(days: 30), calendar: Self.calendar))
        #expect(!prompt(version: "").shouldAsk(now: Self.later(days: 30), calendar: Self.calendar))
    }
}
