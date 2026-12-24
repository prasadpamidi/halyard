import Foundation

// MARK: - QuestionDetails

/// What code can read out of a question without a model: the times it
/// names, and the numbers it compares with.
public struct QuestionDetails: Sendable, Equatable {
    // MARK: Lifecycle

    public init(times: [QuestionTime]? = [], numbers: [Double] = [], mentionsGoal: Bool = false) {
        self.times = times
        self.numbers = numbers
        self.mentionsGoal = mentionsGoal
    }

    public init(reading text: String, now: Date = Date(), timeZone: TimeZone = .current) {
        let today = TableDay.today(now, timeZone: timeZone)
        // "2,500" is one number; "days, 5" is not.
        let plain = text.lowercased().replacing(/(\d),(?=\d{3}(?!\d))/) { $0.1 }
        let words = plain.split { !($0.isLetter || $0.isNumber || "-/.".contains($0)) }
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".-/")) }
            .filter { !$0.isEmpty }
        var reader = QuestionTime.Reader(words: words, today: today, todayNumber: TableDay.number(of: today) ?? 0)
        let times = reader.read()
        self.times = reader.leftOver.contains(where: QuestionTime.isTimeWord) ? nil : times
        self.numbers = reader.leftOver.compactMap(Self.number)
        self.mentionsGoal = !Set(words).isDisjoint(with: ["goal", "goals", "target", "targets", "enough"])
    }

    // MARK: Public

    /// Each time once: none when the question names no time, and `nil`
    /// when it seems to name one this can't read ("since Easter").
    public var times: [QuestionTime]?
    /// The numbers that belong to no time: 2500 in "over 2,500 ml".
    public var numbers: [Double]
    /// Whether it asks about a goal: a model given 1,600 ml and a goal of
    /// 2,800 said the goal was hit.
    public var mentionsGoal: Bool

    /// "The question is about Friday 2026-12-18.", to put before an
    /// answer: a model that worked "Friday" out as another day didn't
    /// believe the right row. `nil` when it names no single days.
    public var namedDays: String? {
        let days = (self.times ?? []).compactMap { time -> String? in
            guard case let .day(day) = time, let number = TableDay.number(of: day) else {
                return nil
            }
            return "\(QuestionTime.weekday(of: number)) \(day)"
        }
        return days.isEmpty ? nil : "The question is about \(days.joined(separator: " and "))."
    }

    // MARK: Private

    /// "2500", "7.5", "100g", "10k".
    private static func number(_ word: String) -> Double? {
        guard let match = word.wholeMatch(of: /(\d+(?:\.\d+)?)(k?)\p{L}{0,5}/), let value = Double(match.1) else {
            return nil
        }
        return match.2 == "k" && word.hasSuffix("k") ? value * 1000 : value
    }
}

// MARK: - QuestionTime

/// The time a question names: "yesterday", "the last two weeks", "since
/// December 5".
///
/// Read by code because Apple's on-device model can't be trusted with it.
/// Given a form with the period as fields it read "two weeks" as two days;
/// given a list of periods to pick from it picked "last 7 days" for
/// questions that name no time (60 and 49 of 80 right). This reads English;
/// `QuestionDetails` leaves other languages, and times this can't read, to the model.
public enum QuestionTime: Sendable, Equatable {
    /// `yyyy-MM-dd`.
    case day(String)
    /// The newest stretch of the data.
    case newest(TableQuery.Period)
    /// First and last day.
    case span(from: String, to: String)

    // MARK: Internal

    static func weekday(of number: Int) -> String {
        // 1970-01-01 was a Thursday, the fourth day.
        Reader.weekdays[((number + 3) % 7 + 7) % 7].capitalized
    }

    /// Whether `text` holds something only a time would, read or not.
    static func isTimeWord(_ word: String) -> Bool {
        self.timeWords.contains(word) || word.wholeMatch(of: /\d{1,2}\/\d{1,2}(\/\d{2,4})?/) != nil
    }

    // MARK: Fileprivate

    fileprivate struct Reader {
        // MARK: Lifecycle

        init(words: [String], today: String, todayNumber: Int) {
            self.words = words
            self.today = today
            self.todayNumber = todayNumber
        }

        // MARK: Internal

        static let weekdays = [
            "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
        ]

        let words: [String]
        let today: String
        let todayNumber: Int
        /// The words that belong to no time.
        private(set) var leftOver: [String] = []

        mutating func read() -> [QuestionTime] {
            // "This week or last week" are two weeks; alone, either is the
            // newest one.
            let text = self.words.joined(separator: " ")
            self.comparesWeeks = text.contains("this week") && text.contains("last week")
            while self.index < self.words.count {
                if let (time, length) = self.next() {
                    if !self.found.contains(time) {
                        self.found.append(time)
                    }
                    self.index += length
                } else {
                    self.leftOver.append(self.word(0))
                    self.index += 1
                }
            }
            return self.found
        }

        // MARK: Private

        private static let months = [
            "january", "february", "march", "april", "may", "june",
            "july", "august", "september", "october", "november", "december",
        ]
        private static let numbers = [
            "a": 1, "one": 1, "couple": 2, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7,
            "eight": 8, "nine": 9, "ten": 10, "eleven": 11, "twelve": 12, "fourteen": 14, "thirty": 30,
        ]

        private var comparesWeeks = false
        private var index = 0
        private var found: [QuestionTime] = []

        private static func month(_ word: String) -> Int? {
            guard word.count >= 3 else {
                return nil
            }
            return self.months
                .firstIndex { $0 == word || $0.prefix(3) == word || (word == "sept" && $0 == "september") }
                .map { $0 + 1 }
        }

        private static func day(year: Int, month: Int, day: Int) -> String? {
            func padded(_ number: Int) -> String {
                number < 10 ? "0\(number)" : "\(number)"
            }
            let text = "\(year)-\(padded(month))-\(padded(day))"
            // 31 November doesn't survive the round trip.
            guard TableDay.isDate(text), TableDay.number(of: text).map(TableDay.text) == text else {
                return nil
            }
            return text
        }

        private static func span(year: Int, month: Int) -> QuestionTime? {
            guard let first = self.day(year: year, month: month, day: 1),
                  let next = self.day(year: month == 12 ? year + 1 : year, month: month == 12 ? 1 : month + 1, day: 1),
                  let last = TableDay.adding(-1, to: next) else {
                return nil
            }
            return .span(from: first, to: last)
        }

        private func word(_ offset: Int) -> String {
            let position = self.index + offset
            return self.words.indices.contains(position) ? self.words[position] : ""
        }

        private func day(_ back: Int) -> String {
            TableDay.text(of: self.todayNumber - back)
        }

        /// The time that starts at the current word, and its length in words.
        private func next() -> (QuestionTime, Int)? {
            if self.comparesWeeks, self.word(0) == "last", self.word(1) == "week" {
                return (.span(from: self.day(13), to: self.day(7)), 2)
            }
            let opening = ["since", "from", "between"].contains(self.word(0)) ? 1 : 0
            guard let (day, length) = self.oneDay(at: opening) else {
                return self.newest() ?? self.calendarPeriod()
            }
            let separators = ["to", "until", "till", "through"] + (self.word(0) == "between" ? ["and"] : [])
            let end = opening + length
            if separators.contains(self.word(end)), let (last, lastLength) = self.oneDay(at: end + 1) {
                return (.span(from: min(day, last), to: max(day, last)), end + 1 + lastLength)
            }
            if self.word(0) == "since" {
                return (.span(from: day, to: max(day, self.today)), end)
            }
            return (.day(day), end)
        }

        private func oneDay(at offset: Int) -> (String, Int)? {
            var start = offset
            if ["the", "on"].contains(self.word(start)) {
                start += 1
            }
            let skipped = start - offset
            let first = self.word(start)
            switch first {
            case "today", "tonight":
                return (self.today, skipped + 1)
            case "yesterday", "yesterdays":
                return (self.day(1), skipped + 1)
            // Trackers file a night under the day it ended.
            case "last" where self.word(start + 1) == "night":
                return (self.today, skipped + 2)
            case "day" where self.word(start + 1) == "before" && self.word(start + 2) == "yesterday":
                return (self.day(2), skipped + 3)
            default:
                break
            }
            if let iso = self.isoDay(first) {
                return (iso, skipped + 1)
            }
            if let (count, length) = self.count(at: start), self.word(start + length + 1) == "ago" {
                switch self.word(start + length) {
                case "day", "days": return (self.day(count), skipped + length + 2)
                case "week", "weeks": return (self.day(count * 7), skipped + length + 2)
                default: break
                }
            }
            if let (day, length) = self.monthDay(at: start) {
                return (day, skipped + length)
            }
            return self.weekday(at: start).map { ($0.0, skipped + $0.1) }
        }

        private func isoDay(_ word: String) -> String? {
            guard let match = word.wholeMatch(of: /(\d{4})-(\d{1,2})-(\d{1,2})/),
                  let year = Int(match.1), let month = Int(match.2), let day = Int(match.3) else {
                return nil
            }
            return Self.day(year: year, month: month, day: day)
        }

        /// "December 11", "11 December", "the 16th of December", "Dec 5 2026".
        private func monthDay(at offset: Int) -> (String, Int)? {
            func number(_ offset: Int) -> Int? {
                self.word(offset).wholeMatch(of: /(\d{1,2})(?:st|nd|rd|th)?/).flatMap { Int($0.1) }
            }
            var length: Int
            let month: Int
            let day: Int
            if let found = Self.month(self.word(offset)), let number = number(offset + 1) {
                (month, day, length) = (found, number, 2)
            } else if let number = number(offset), let found = Self.month(self.word(offset + 1)) {
                (month, day, length) = (found, number, 2)
            } else if let number = number(offset), self.word(offset + 1) == "of",
                      let found = Self.month(self.word(offset + 2)) {
                (month, day, length) = (found, number, 3)
            } else {
                return nil
            }
            if let year = Int(self.word(offset + length)), (1900...2100).contains(year) {
                length += 1
                return Self.day(year: year, month: month, day: day).map { ($0, length) }
            }
            // Without a year, the last time that date came round.
            guard let year = Int(self.today.prefix(4)),
                  let thisYear = Self.day(year: year, month: month, day: day) else {
                return nil
            }
            let latest = thisYear <= self.today ? thisYear : Self.day(year: year - 1, month: month, day: day)
            return latest.map { ($0, length) }
        }

        private func weekday(at offset: Int) -> (String, Int)? {
            let isLast = self.word(offset) == "last"
            guard let position = Self.weekdays.firstIndex(of: self.word(offset + (isLast ? 1 : 0))) else {
                return nil
            }
            // 1970-01-01 was a Thursday, the fourth day.
            let today = ((self.todayNumber + 3) % 7 + 7) % 7
            let back = (today - position + 7) % 7
            return (self.day(back == 0 && isLast ? 7 : back), isLast ? 2 : 1)
        }

        /// "last 10 days", "the past fortnight", "last week".
        private func newest() -> (QuestionTime, Int)? {
            guard ["last", "past", "previous"].contains(self.word(0)) else {
                return nil
            }
            let (count, length) = self.count(at: 1) ?? (1, 0)
            let unit: TableQuery.Period.Unit
            var times = 1
            switch self.word(1 + length) {
            case "day", "days", "night", "nights":
                unit = .days
            case "week", "weeks":
                unit = .weeks
            case "fortnight", "fortnights":
                (unit, times) = (.weeks, 2)
            case "month", "months":
                if length == 0, self.word(0) != "past" {
                    return self.lastMonth().map { ($0, 2) }
                }
                unit = .months
            case "year", "years":
                (unit, times) = (.months, 12)
            default:
                return nil
            }
            guard count > 0 else {
                return nil
            }
            return (.newest(.init(count: count * times, unit: unit)), 2 + length)
        }

        /// "this week", "this month", "in November".
        private func calendarPeriod() -> (QuestionTime, Int)? {
            if self.word(0) == "this" {
                switch self.word(1) {
                case "week":
                    let week = QuestionTime.span(from: self.day(6), to: self.today)
                    return (self.comparesWeeks ? week : .newest(.init(count: 1, unit: .weeks)), 2)
                case "month": return (.span(from: self.today.prefix(8) + "01", to: self.today), 2)
                case "year": return (.span(from: self.today.prefix(5) + "01-01", to: self.today), 2)
                default: return nil
                }
            }
            guard ["in", "during", "for", "since"].contains(self.word(0)), let month = Self.month(self.word(1)),
                  var year = Int(self.today.prefix(4)) else {
                return nil
            }
            var length = 2
            if let named = Int(self.word(2)), (1900...2100).contains(named) {
                (year, length) = (named, 3)
            } else if let first = Self.day(year: year, month: month, day: 1), first > self.today {
                year -= 1
            }
            guard let span = Self.span(year: year, month: month) else {
                return nil
            }
            if self.word(0) == "since", case let .span(from, _) = span {
                return (.span(from: from, to: self.today), length)
            }
            return (span, length)
        }

        private func lastMonth() -> QuestionTime? {
            guard let year = Int(self.today.prefix(4)), let month = Int(self.today.dropFirst(5).prefix(2)) else {
                return nil
            }
            return Self.span(year: month == 1 ? year - 1 : year, month: month == 1 ? 12 : month - 1)
        }

        /// A number and how many words it took: "10", "two", "a couple of".
        private func count(at offset: Int) -> (Int, Int)? {
            let first = self.word(offset)
            if let number = Int(first), number > 0, number < 1000 {
                return (number, 1)
            }
            if first == "a", self.word(offset + 1) == "couple" {
                return (2, self.word(offset + 2) == "of" ? 3 : 2)
            }
            if first == "couple" {
                return (2, self.word(offset + 1) == "of" ? 2 : 1)
            }
            return Self.numbers[first].map { ($0, 1) }
        }
    }

    // MARK: Private

    private static let timeWords: Set<String> = [
        "ago", "since", "until", "between", "before", "after", "recent", "recently", "lately", "weekend", "weekends",
        "yesterday", "january", "february", "april", "june", "july", "august", "september", "october", "november",
        "december", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday", "christmas",
    ]
}
