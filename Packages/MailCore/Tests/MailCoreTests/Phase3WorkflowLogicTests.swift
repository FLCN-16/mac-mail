import Foundation
import MailCore
import Testing

/// Phase 3 MailCore coverage: natural-language commitment dates (SCH-06),
/// assistant response parsing, and the scripted assistant contract
/// (AI-*, RD-09).
struct Phase3WorkflowLogicTests {

    // Fixed anchor: Wed 2026-12-02 12:00:00 UTC.
    private let now = Date(timeIntervalSince1970: 1_796_212_800)
    private var calendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        return cal
    }

    private func parse(_ text: String, locale: Locale = Locale(identifier: "en_US_POSIX")) -> CommitmentDateParser.Parse? {
        CommitmentDateParser.firstDate(in: text, now: now, calendar: calendar, locale: locale)
    }

    // MARK: - CommitmentDateParser

    @Test("Relative offsets resolve from the injected clock")
    func relativeOffsets() throws {
        let days = try #require(parse("I'll send the signed PDF in 3 days"))
        #expect(calendar.isDate(days.date, inSameDayAs: now.addingTimeInterval(3 * 86_400)))
        #expect(days.matchedText == "in 3 days")

        let hours = try #require(parse("back to you in 45 minutes"))
        #expect(hours.date.timeIntervalSince(now) == 45 * 60)

        let week = try #require(parse("in a week then"))
        #expect(calendar.isDate(week.date, inSameDayAs: now.addingTimeInterval(7 * 86_400)))
    }

    @Test("Deictic days resolve to the right day and hour")
    func deicticDays() throws {
        let tomorrow = try #require(parse("tomorrow works"))
        #expect(calendar.isDate(tomorrow.date, inSameDayAs: now.addingTimeInterval(86_400)))

        let tonight = try #require(parse("let's finish tonight"))
        #expect(calendar.isDate(tonight.date, inSameDayAs: now))
        #expect(calendar.component(.hour, from: tonight.date) == 20)

        let after = try #require(parse("day after tomorrow"))
        #expect(calendar.isDate(after.date, inSameDayAs: now.addingTimeInterval(2 * 86_400)))
    }

    @Test("Week phrases honor the calendar's first weekday")
    func weekPhrases() throws {
        var cal = calendar
        cal.firstWeekday = 2 // weeks start Monday

        // 2026-12-02 is a Wednesday.
        let eow = try #require(CommitmentDateParser.firstDate(
            in: "by end of week", now: now, calendar: cal, locale: Locale(identifier: "en_US_POSIX")))
        #expect(calendar.isDate(eow.date, inSameDayAs: now.addingTimeInterval(2 * 86_400)))

        let nextWeek = try #require(CommitmentDateParser.firstDate(
            in: "next week", now: now, calendar: cal, locale: Locale(identifier: "en_US_POSIX")))
        // The Monday of the following week.
        #expect(calendar.isDate(nextWeek.date, inSameDayAs: now.addingTimeInterval(5 * 86_400)))
    }

    @Test("Weekday names resolve to the next occurrence")
    func weekdayNames() throws {
        // 2026-12-02 is a Wednesday; the next Tuesday is 2026-12-08.
        let tuesday = try #require(parse("let's sync on Tuesday"))
        #expect(calendar.isDate(tuesday.date, inSameDayAs: now.addingTimeInterval(6 * 86_400)))
        #expect(tuesday.matchedText == "tuesday")
    }

    @Test("Month-day dates parse, roll to next year when past, and honor an explicit year")
    func monthDayDates() throws {
        let future = try #require(parse("we ship on March 3"))
        #expect(calendar.component(.month, from: future.date) == 3)
        #expect(calendar.component(.day, from: future.date) == 3)
        #expect(calendar.component(.year, from: future.date) == 2027) // March 2026 already passed

        let explicit = try #require(parse("by March 3, 2028"))
        #expect(calendar.component(.year, from: explicit.date) == 2028)

        let dayFirst = try #require(parse("5 December then"))
        #expect(calendar.component(.month, from: dayFirst.date) == 12)
        #expect(calendar.component(.day, from: dayFirst.date) == 5)
        #expect(calendar.component(.year, from: dayFirst.date) == 2026)
    }

    @Test("Locale month symbols are honored")
    func localeMonthNames() throws {
        let french = try #require(parse("avant le 5 décembre", locale: Locale(identifier: "fr_FR")))
        #expect(calendar.component(.month, from: french.date) == 12)
        #expect(calendar.component(.day, from: french.date) == 5)
    }

    @Test("Clock times refine the resolved day")
    func clockTimes() throws {
        let refined = try #require(parse("tomorrow at 3pm"))
        let tomorrow = now.addingTimeInterval(86_400)
        #expect(calendar.isDate(refined.date, inSameDayAs: tomorrow))
        #expect(calendar.component(.hour, from: refined.date) == 15)

        let iso = try #require(parse("at 15:30 today"))
        #expect(calendar.component(.hour, from: iso.date) == 15)
        #expect(calendar.component(.minute, from: iso.date) == 30)
    }

    @Test("Text without a date phrase returns nil")
    func noDate() {
        #expect(parse("just checking in") == nil)
        #expect(parse("") == nil)
    }

    // MARK: - AssistantResponseParser

    @Test("Triage parser accepts the prompted shape and rejects garbage")
    func triageParsing() {
        let ok = AssistantResponseParser.triage("updates :: Newsletter, no ask")
        #expect(ok?.category == "updates")
        #expect(ok?.rationale == "Newsletter, no ask")

        let minimal = AssistantResponseParser.triage("promotions:")
        #expect(minimal?.rationale == "promotions")

        #expect(AssistantResponseParser.triage("no separator here") == nil)
        #expect(AssistantResponseParser.triage("") == nil)
    }

    @Test("Thread-action parser keeps known kinds and skips unknown ones")
    func threadActionParsing() {
        let actions = AssistantResponseParser.threadActions("""
        reply :: They asked two direct questions
        archive :: FYI only, no ask
        nonsense :: injected kind
        """)
        #expect(actions.count == 2)
        #expect(actions.first?.kind == .reply)
        #expect(actions.first?.rationale == "They asked two direct questions")
        #expect(actions.last?.kind == .archive)
    }

    // MARK: - ScriptedMailAssistant

    @Test("Scripted assistant is deterministic and records calls")
    func scriptedHappyPath() async throws {
        let assistant = ScriptedMailAssistant()
        let context = AssistantThreadContext(subject: "Hi", participants: ["a@x.test"], messageTexts: ["Body"])

        #expect(assistant.isAvailable)
        #expect(try await assistant.summarize(thread: context) == "Scripted summary.")
        #expect(try await assistant.rewrite("text", instruction: "Polish") == "Scripted rewrite.")
        #expect(try await assistant.translate("text", to: "German") == "Scripted translation.")
        #expect(try await assistant.draftReply(to: "text", instruction: nil) == "Scripted reply.")
        #expect(assistant.callCounts["summarize"] == 1)
        #expect(assistant.callCounts["rewrite"] == 1)
    }

    @Test("Scripted assistant throws unavailable, never serves, when disabled")
    func scriptedDisabled() async {
        let assistant = ScriptedMailAssistant(available: false)
        let context = AssistantThreadContext(subject: "Hi", participants: [], messageTexts: ["Body"])

        #expect(!assistant.isAvailable)
        #expect(assistant.unavailableReason != nil)
        await #expect(throws: MailAssistantError.self) {
            _ = try await assistant.summarize(thread: context)
        }
        #expect(assistant.callCounts["summarize"] == 1)
    }
}
