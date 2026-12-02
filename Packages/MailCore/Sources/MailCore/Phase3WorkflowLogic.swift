import Foundation

/// Natural-language date parsing for commitments and follow-ups (SCH-06).
///
/// Pure and clock/locale-injected so callers (and tests) can pin `now`,
/// the calendar (first-weekday matters for "end of week"), and the locale
/// (month and weekday symbols). Recognizes relative offsets ("in 3 days"),
/// deictic days ("tomorrow"), week phrases ("end of week", "next week",
/// "weekend"), weekday names ("next Tuesday"), and month-day dates
/// ("Dec 5", "5 December", "March 3, 2027"), optionally refined by a clock
/// time ("at 3pm", "at 15:30").
public enum CommitmentDateParser {

    public struct Parse: Equatable, Sendable {
        /// The resolved instant.
        public var date: Date
        /// The matched phrase, trimmed of surrounding whitespace.
        public var matchedText: String

        public init(date: Date, matchedText: String) {
            self.date = date
            self.matchedText = matchedText
        }
    }

    /// Finds the first date phrase in `text`, or nil when none parses.
    public static func firstDate(
        in text: String,
        now: Date = .now,
        calendar: Calendar = .current,
        locale: Locale = .current
    ) -> Parse? {
        let lower = text.lowercased()
        for matcher in matchers(calendar: calendar, locale: locale) {
            if let parse = matcher(lower, now, calendar) {
                // Refine the resolved day with a trailing/preceding clock time.
                if let time = timeOfDay(in: lower) {
                    let refined = calendar.date(
                        bySettingHour: time.hour,
                        minute: time.minute,
                        second: 0,
                        of: parse.date
                    ) ?? parse.date
                    // A stated time earlier than `now` on today's date means
                    // the writer meant the next occurrence of that day, not
                    // the past.
                    if refined > now || !calendar.isDate(parse.date, inSameDayAs: now) {
                        return Parse(date: refined, matchedText: parse.matchedText)
                    }
                }
                return parse
            }
        }
        return nil
    }

    // MARK: - Matchers (evaluated in priority order)

    private typealias Matcher = (String, Date, Calendar) -> Parse?

    private static func matchers(calendar: Calendar, locale: Locale) -> [Matcher] {
        [
            relativeOffset,
            deicticDays(calendar: calendar),
            weekPhrases(calendar: calendar),
            weekdayName(calendar: calendar, locale: locale),
            monthDay(locale: locale)
        ]
    }

    /// "in 3 days", "in 45 minutes", "in a week"
    private static func relativeOffset(_ text: String, now: Date, calendar: Calendar) -> Parse? {
        let pattern = "\\bin (a|an|\\d+) (minute|hour|day|week)s?\\b"
        guard let match = text.range(of: pattern, options: .regularExpression) else { return nil }
        let phrase = String(text[match])
        let numberWord = phrase.dropFirst(3) // "in "
        let amount: Int
        if numberWord.hasPrefix("a") { amount = 1 } else {
            amount = Int(numberWord.split(separator: " ").first ?? "") ?? 0
        }
        guard amount > 0 else { return nil }
        let unit = phrase.contains("minute") ? "minute"
            : phrase.contains("hour") ? "hour"
            : phrase.contains("week") ? "week" : "day"
        let component: Calendar.Component =
            unit == "minute" ? .minute : unit == "hour" ? .hour : unit == "week" ? .day : .day
        let multiplier = unit == "week" ? 7 : 1
        guard let date = calendar.date(byAdding: component, value: amount * multiplier, to: now) else { return nil }
        return Parse(date: date, matchedText: phrase.trimmingCharacters(in: .whitespaces))
    }

    /// "today", "tonight", "tomorrow", "day after tomorrow"
    private static func deicticDays(calendar: Calendar) -> Matcher {
        { text, now, cal in
            let table: [(String, Int, Int)] = [
                ("day after tomorrow", 2, 9),
                ("tomorrow", 1, 9),
                ("tonight", 0, 20),
                ("today", 0, 9)
            ]
            for (phrase, dayOffset, hour) in table where text.contains(phrase) {
                guard let day = cal.date(byAdding: .day, value: dayOffset, to: now) else { continue }
                let atHour = cal.date(bySettingHour: hour, minute: 0, second: 0, of: day) ?? day
                return Parse(date: atHour, matchedText: phrase)
            }
            return nil
        }
    }

    /// "end of day"/"eod", "end of week"/"eow", "next week", "weekend"
    private static func weekPhrases(calendar: Calendar) -> Matcher {
        { text, now, cal in
            if text.range(of: "\\b(end of (the )?day|eod)\\b", options: .regularExpression) != nil {
                guard let today = cal.date(bySettingHour: 18, minute: 0, second: 0, of: now) else { return nil }
                return Parse(date: today, matchedText: matchedRange(text, "end of the day") ?? "end of day")
            }
            if text.range(of: "\\b(end of (the )?week|eow)\\b", options: .regularExpression) != nil {
                guard let friday = nextWeekday(from: now, weekday: 6, calendar: cal, includingToday: true) else { return nil }
                let atEOD = cal.date(bySettingHour: 18, minute: 0, second: 0, of: friday) ?? friday
                return Parse(date: atEOD, matchedText: "end of week")
            }
            if text.range(of: "\\bnext week\\b", options: .regularExpression) != nil {
                guard let monday = nextWeekday(from: now, weekday: 2, calendar: cal, includingToday: false) else { return nil }
                let atEOD = cal.date(bySettingHour: 9, minute: 0, second: 0, of: monday) ?? monday
                return Parse(date: atEOD, matchedText: "next week")
            }
            if text.range(of: "\\b(this )?weekend\\b", options: .regularExpression) != nil {
                guard let saturday = nextWeekday(from: now, weekday: 7, calendar: cal, includingToday: true) else { return nil }
                return Parse(date: saturday, matchedText: "weekend")
            }
            return nil
        }
    }

    /// "Tuesday", "next Tuesday" — matched against English names and the
    /// calendar's locale weekday symbols.
    private static func weekdayName(calendar: Calendar, locale: Locale) -> Matcher {
        { text, now, cal in
            let english = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
            for (index, name) in english.enumerated() {
                let weekday = index + 1
                // "next X" means the occurrence after the immediate one; a bare
                // weekday means the next occurrence (today counts when it is
                // still that weekday).
                if text.range(of: "\\bnext \(name)\\b", options: .regularExpression) != nil {
                    guard let next = nextWeekday(from: now, weekday: weekday, calendar: cal, includingToday: false),
                          let after = cal.date(byAdding: .day, value: 7, to: next) else { continue }
                    return Parse(date: after, matchedText: "next \(name)")
                }
                if text.range(of: "\\b\(name)\\b", options: .regularExpression) != nil {
                    guard let next = nextWeekday(from: now, weekday: weekday, calendar: cal, includingToday: true) else { continue }
                    return Parse(date: next, matchedText: name)
                }
            }
            // Locale weekday symbols (e.g. French "mardi") — bare form only.
            // Symbols come from the injected locale, not the calendar's, so
            // callers control localization.
            var localeCalendar = cal
            localeCalendar.locale = locale
            var localeSymbols: [(symbol: String, weekday: Int)] = []
            for (index, symbol) in localeCalendar.weekdaySymbols.enumerated() {
                localeSymbols.append((symbol.lowercased(), index + 1))
            }
            for (index, symbol) in localeCalendar.shortWeekdaySymbols.enumerated() {
                let trimmed = symbol.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
                localeSymbols.append((trimmed, index + 1))
            }
            for (symbol, weekday) in localeSymbols {
                guard symbol.count >= 3,
                      text.range(of: "\\b\(symbol)\\b", options: .regularExpression) != nil else { continue }
                if let next = nextWeekday(from: now, weekday: weekday, calendar: cal, includingToday: true) {
                    return Parse(date: next, matchedText: symbol)
                }
            }
            return nil
        }
    }

    /// "Dec 5", "December 5, 2027", "5 December" — matched against English
    /// month names and the locale's month symbols.
    private static func monthDay(locale: Locale) -> Matcher {
        { text, now, cal in
            let english = ["january", "february", "march", "april", "may", "june", "july",
                           "august", "september", "october", "november", "december"]
            // Month names come from the injected locale, not the calendar's,
            // so callers control localization.
            var localeCalendar = cal
            localeCalendar.locale = locale
            var months: [String] = english
            months.append(contentsOf: localeCalendar.monthSymbols.map { $0.lowercased() })
            months.append(contentsOf: localeCalendar.shortMonthSymbols.map { $0.lowercased() })
            let monthIndex: (String) -> Int? = { token in
                months.firstIndex(of: token).map { $0 % 12 + 1 }
            }

            // "month day[, year]" or "day month[, year]"
            let patterns: [(regex: String, monthFirst: Bool)] = [
                ("\\b([a-zà-ÿ]+) (\\d{1,2})(st|nd|rd|th)?(,? (\\d{4}))?\\b", true),
                ("\\b(\\d{1,2})(st|nd|rd|th)? ([a-zà-ÿ]+)(,? (\\d{4}))?\\b", false)
            ]
            for pattern in patterns {
                guard let match = text.range(of: pattern.regex, options: .regularExpression) else { continue }
                let phrase = String(text[match])
                let tokens = phrase
                    .replacingOccurrences(of: ",", with: " ")
                    .split(separator: " ")
                    .map { $0.lowercased() }
                var monthToken: String?, dayToken: String?, yearToken: String?
                if pattern.monthFirst {
                    monthToken = tokens.first.flatMap(monthIndex) != nil ? tokens.first : nil
                    dayToken = tokens.dropFirst().first
                    yearToken = tokens.last
                } else {
                    dayToken = tokens.first
                    monthToken = tokens.dropFirst().first.flatMap(monthIndex) != nil ? tokens.dropFirst().first : nil
                    yearToken = tokens.last
                }
                guard let dayText = dayToken, let monthText = monthToken,
                      let day = Int(dayText.filter(\.isNumber)),
                      day >= 1, day <= 31,
                      let month = monthIndex(monthText) else { continue }
                var components = DateComponents()
                components.day = day
                components.month = month
                var explicitYear = false
                if let last = yearToken, let year = Int(last.filter(\.isNumber)), year >= 2000 {
                    components.year = year
                    explicitYear = true
                } else {
                    // Assume this year; roll forward below when already past.
                    components.year = cal.component(.year, from: now)
                }
                guard var resolved = cal.date(from: components) else { continue }
                // A bare month-day in the past rolls to next year.
                if resolved < now, !explicitYear {
                    components.year = cal.component(.year, from: now) + 1
                    resolved = cal.date(from: components) ?? resolved
                }
                return Parse(date: cal.startOfDay(for: resolved), matchedText: phrase.trimmingCharacters(in: .whitespaces))
            }
            return nil
        }
    }

    /// Optional clock-time refinement: "at 3pm", "at 15:30", "at 9".
    private static func timeOfDay(in text: String) -> (hour: Int, minute: Int)? {
        guard let match = text.range(of: "\\bat (\\d{1,2})(?::(\\d{2}))? ?(am|pm)?\\b", options: .regularExpression) else {
            return nil
        }
        let phrase = String(text[match]).replacingOccurrences(of: "at ", with: "")
        let parts = phrase
            .replacingOccurrences(of: "am", with: "")
            .replacingOccurrences(of: "pm", with: "")
            .trimmingCharacters(in: .whitespaces)
            .split(separator: ":")
        guard var hour = Int(parts.first ?? ""), (1...23).contains(hour) else { return nil }
        let minute = parts.count > 1 ? Int(parts[1]) ?? 0 : 0
        if phrase.hasSuffix("pm"), hour < 12 { hour += 12 }
        if phrase.hasSuffix("am"), hour == 12 { hour = 0 }
        return (hour, minute)
    }

    // MARK: - Calendar helpers

    private static func nextWeekday(
        from date: Date,
        weekday: Int,
        calendar: Calendar,
        includingToday: Bool
    ) -> Date? {
        var day = calendar.startOfDay(for: date)
        for _ in 0..<8 {
            if calendar.component(.weekday, from: day) == weekday {
                if includingToday || day != calendar.startOfDay(for: date) {
                    return day
                }
            }
            day = calendar.date(byAdding: .day, value: 1, to: day) ?? day
        }
        return nil
    }

    /// The canonical phrase shape for matchers whose regex matches several
    /// spellings, so `matchedText` stays stable for the UI.
    private static func matchedRange(_ text: String, _ longest: String) -> String? {
        if text.contains(longest) { return longest }
        return nil
    }
}
