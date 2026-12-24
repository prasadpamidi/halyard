import Foundation
import Halyard

// MARK: - QueryFormEval

/// Questions about made-up tool results, each with the `TableQuery` that
/// answers it, to score a model that fills in a `TableQueryForm`.
///
/// "dev" questions have been read and acted on. "holdout" ones have not;
/// once their misses have been, move them to "dev" and write new ones.
public enum QueryFormEval {
    // MARK: Public

    public struct Question: Sendable {
        public let text: String
        public let query: TableQuery
        public let split: String
        /// Which of `results` it is about.
        public let result: String

        /// The value a right answer has, in the JSON of `result`.
        public func expected() throws -> Double? {
            guard let text = QueryFormEval.results[self.result], let tables = ResultTables(text: text) else {
                return nil
            }
            return try self.query.answer(from: tables.tables, timeZone: QueryFormEval.timeZone).value
        }
    }

    public static let timeZone = TimeZone(identifier: "UTC") ?? .current
    /// Noon on 2026-12-20, the newest day in the data.
    public static let now = Date(timeIntervalSince1970: 1_797_768_000)

    /// The tool results by name: a month of health data twenty columns
    /// wide, shops with no dates, and two lists that share column names.
    public static let results: [String: String] = [
        "health": Self.health(),
        "shops": """
        {"stores":[
        {"name":"Harbour","city":"Cork","sales":{"orders":412,"revenue":"$18,240.50"},"staff":9,"rating":4.4},
        {"name":"Mill Lane","city":"Galway","sales":{"orders":388,"revenue":"$21,905.00"},"staff":12,"rating":4.7},
        {"name":"Station","city":"Dublin","sales":{"orders":951,"revenue":"$39,114.25"},"staff":21,"rating":3.9},
        {"name":"Airport","city":"Shannon","sales":{"orders":207,"revenue":"$9,870.75"},"staff":6,"rating":4.1},
        {"name":"Market","city":"Limerick","sales":{"orders":530,"revenue":"$17,002.00"},"staff":8,"rating":4.6}]}
        """,
        "trips": """
        {"flights":[{"date":"2026-10-04","cost":310,"km":1450},{"date":"2026-11-12","cost":520,"km":5600},
        {"date":"2026-12-02","cost":95,"km":480}],
        "trains":[{"date":"2026-10-09","cost":42,"km":210},{"date":"2026-11-20","cost":18,"km":90},
        {"date":"2026-12-11","cost":66,"km":340},{"date":"2026-12-13","cost":66,"km":340}]}
        """,
    ]

    public static let questions: [Question] = Self.dev + Self.dev2 + Self.dev3 + Self.dev4 + Self.holdout

    /// Whether `answer`, a sentence from the model, gives `expected`:
    /// the number itself, or it rounded to a whole one. Dates don't
    /// count: "2 drinks on Dec 8" doesn't give 8.
    public static func gives(_ expected: Double, in answer: String) -> Bool {
        // Whole names, or "8 separate drinks" is a day in September.
        let months = "jan(uary)?|feb(ruary)?|mar(ch)?|apr(il)?|may|june?|july?|aug(ust)?|sept?(ember)?|oct(ober)?"
            + "|nov(ember)?|dec(ember)?"
        let dates = [
            #"\d{4}-\d{2}-\d{2}"#, #"(?i)\b(\#(months))\.? \d{1,2}(st|nd|rd|th)?\b(, \d{4}\b)?"#,
            #"(?i)\b\d{1,2}(st|nd|rd|th)?( of)? (\#(months))\b"#,
        ]
        let plain = dates.reduce(answer) { text, date in
            text.replacingOccurrences(of: date, with: " ", options: .regularExpression)
        }.replacingOccurrences(of: ",", with: "")
        let numbers = plain.split { !($0.isNumber || $0 == ".") }.compactMap { part in
            Double(part.trimmingCharacters(in: CharacterSet(charactersIn: ".")))
        }
        return numbers.contains { abs($0 - expected) < 0.06 || $0 == expected.rounded() }
    }

    // MARK: Private

    private static let dev: [Question] = [
        Self.health("How much did I drink on 2026-12-12?", "hydration.total_ml", .valueOnDate, date: "2026-12-12"),
        Self.health("What was my water target on 2026-12-09?", "hydration.goal_ml", .valueOnDate, date: "2026-12-09"),
        Self.health("On average, how much water do I get through a day?", "hydration.total_ml", .average),
        Self.health("How many drinks did I log in total?", "hydration.logs_count", .total),
        Self.health("Which was my biggest eating day, in calories?", "nutrition.calories", .highest),
        Self.health(
            "What did I eat on 2026-12-17, in calories?",
            "nutrition.calories",
            .valueOnDate,
            date: "2026-12-17"
        ),
        Self.health("What's my average protein this past week?", "nutrition.protein_g", .average, last: 7),
        Self.health(
            "How many days did I get more than 100 g of protein?", "nutrition.protein_g", .countAbove, threshold: 100
        ),
        Self.health("What's the least fat I ate in a day?", "nutrition.fat_g", .lowest),
        Self.health("Average carbs over the last 10 days?", "nutrition.carbs_g", .average, last: 10),
        Self.health("What's the furthest I walked in a day, in steps?", "activity.steps", .highest),
        Self.health("How many days did I walk under 5000 steps?", "activity.steps", .countBelow, threshold: 5000),
        Self.health("Total steps in the last 3 days?", "activity.steps", .total, last: 3),
        Self.health("How many minutes did I exercise in total?", "activity.active_min", .total),
        Self.health(
            "How many calories did I burn on 2026-12-15?", "activity.kcal_burned", .valueOnDate, date: "2026-12-15"
        ),
        Self.health("What was my worst night's sleep?", "sleep.hours", .lowest),
        Self.health("How many nights did I sleep less than 6 hours?", "sleep.hours", .countBelow, threshold: 6),
        Self.health("How much deep sleep do I get on average?", "sleep.deep_min", .average),
        Self.health("How long did I sleep on 2026-12-18?", "sleep.hours", .valueOnDate, date: "2026-12-18"),
        Self.health("What was my best recovery score?", "readiness.score", .highest),
        Self.health("How recovered was I on 2026-12-14?", "readiness.score", .valueOnDate, date: "2026-12-14"),
        Self.health("What was my lowest HRV in the last two weeks?", "readiness.hrv_ms", .lowest, last: 14),
        Self.health("What did I weigh on 2026-12-20?", "body.weight_kg", .valueOnDate, date: "2026-12-20"),
        Self.health("What's my average weight for the month?", "body.weight_kg", .average),
    ].map { $0("dev") }

    /// Held out until 2026-12-23.
    private static let dev2: [Question] = [
        Self.health("How much water did I have yesterday?", "hydration.total_ml", .valueOnDate, date: "2026-12-19"),
        Self.health("Add up everything I drank over the past fortnight.", "hydration.total_ml", .total, last: 14),
        Self.health("Which day did I drink the least?", "hydration.total_ml", .lowest),
        Self.health("On how many days did I drink over 2500 ml?", "hydration.total_ml", .countAbove, threshold: 2500),
        Self.health("Typical daily calorie intake?", "nutrition.calories", .average),
        Self.health("Calories eaten in the last week, all together?", "nutrition.calories", .total, last: 7),
        Self.health(
            "How much protein did I eat on December 11?",
            "nutrition.protein_g",
            .valueOnDate,
            date: "2026-12-11"
        ),
        Self.health("Most carbs I had in one day during the last 5 days?", "nutrition.carbs_g", .highest, last: 5),
        Self.health("Days with fat below 50 grams?", "nutrition.fat_g", .countBelow, threshold: 50),
        Self.health("How many steps did I take today?", "activity.steps", .valueOnDate, date: "2026-12-20"),
        Self.health("My laziest day by step count?", "activity.steps", .lowest),
        Self.health("Average steps for the last three weeks?", "activity.steps", .average, last: 21),
        Self.health("Number of days I beat 10000 steps?", "activity.steps", .countAbove, threshold: 10000),
        Self.health("Longest workout time in a single day?", "activity.active_min", .highest),
        Self.health("Sum of calories burned in the last 4 days?", "activity.kcal_burned", .total, last: 4),
        Self.health("How many hours do I normally sleep?", "sleep.hours", .average),
        Self.health("Best night of sleep in the past two weeks?", "sleep.hours", .highest, last: 14),
        Self.health("Deep sleep on the 16th of December?", "sleep.deep_min", .valueOnDate, date: "2026-12-16"),
        Self.health("Nights with more than 8 hours of sleep?", "sleep.hours", .countAbove, threshold: 8),
        Self.health("What's my HRV been averaging this week?", "readiness.hrv_ms", .average, last: 7),
        Self.health("How often was my readiness under 40?", "readiness.score", .countBelow, threshold: 40),
        Self.health("Heaviest I've been?", "body.weight_kg", .highest),
        Self.health(
            "What weight am I aiming for as of 2026-12-20?",
            "body.goal_weight_kg",
            .valueOnDate,
            date: "2026-12-20"
        ),
        Self.health("¿Cuánta agua bebí el 13 de diciembre?", "hydration.total_ml", .valueOnDate, date: "2026-12-13"),
        Self.about("shops", "Which shop took the most money?", "sales.revenue", .highest),
        Self.about("shops", "How many orders were there across all shops?", "sales.orders", .total),
        Self.about("shops", "Which place has the worst reviews?", "rating", .lowest),
        Self.about("shops", "How many people work there altogether?", "staff", .total),
        Self.about("shops", "How many shops made over $18,000?", "sales.revenue", .countAbove, threshold: 18000),
        Self.about("trips", "How much did I spend on flights?", "flights.cost", .total),
        Self.about("trips", "What was my priciest train ticket?", "trains.cost", .highest),
        Self.about("trips", "How far have I gone by train in total?", "trains.km", .total),
    ].map { $0("dev") }

    /// Held out until 2026-12-23.
    private static let dev3: [Question] = [
        Self.health("How much did I drink over the last two weeks?", "hydration.total_ml", .total, last: 14),
        Self.health("Water intake on 2026-11-30?", "hydration.total_ml", .valueOnDate, date: "2026-11-30"),
        Self.health("Best hydration day in the past 10 days?", "hydration.total_ml", .highest, last: 10),
        Self.health("Usual number of drinks per day?", "hydration.logs_count", .average),
        Self.health("Lowest calorie day of the last two weeks?", "nutrition.calories", .lowest, last: 14),
        Self.health("Am I averaging enough protein? Use the last 3 weeks.", "nutrition.protein_g", .average, last: 21),
        Self.health("Total protein for the past five days", "nutrition.protein_g", .total, last: 5),
        Self.health("How many days did I go over 300 g of carbs?", "nutrition.carbs_g", .countAbove, threshold: 300),
        Self.health(
            "How many calories did I have the day before yesterday?",
            "nutrition.calories",
            .valueOnDate,
            date: "2026-12-18"
        ),
        Self.health("Steps on Dec 5?", "activity.steps", .valueOnDate, date: "2026-12-05"),
        Self.health("How far did I walk in total this past week, in steps?", "activity.steps", .total, last: 7),
        Self.health("Average active minutes in the last 6 days?", "activity.active_min", .average, last: 6),
        Self.health("Days I exercised less than 30 minutes?", "activity.active_min", .countBelow, threshold: 30),
        Self.health("Shortest night in the last week?", "sleep.hours", .lowest, last: 7),
        Self.health("Hours slept in total over the last 3 nights?", "sleep.hours", .total, last: 3),
        Self.health("Record amount of deep sleep?", "sleep.deep_min", .highest),
        Self.health("Mean recovery score, past two weeks?", "readiness.score", .average, last: 14),
        Self.health("What's the top HRV I've had?", "readiness.hrv_ms", .highest),
        Self.health("My lightest weigh-in?", "body.weight_kg", .lowest),
        Self.health("Wie viele Schritte bin ich gestern gegangen?", "activity.steps", .valueOnDate, date: "2026-12-19"),
        Self.about("shops", "What's the average rating of our shops?", "rating", .average),
        Self.about("shops", "Fewest staff in any shop?", "staff", .lowest),
        Self.about("trips", "Total train fares?", "trains.cost", .total),
        Self.about("trips", "Longest flight in km?", "flights.km", .highest),
    ].map { $0("dev") }

    /// Held out until 2026-12-23.
    private static let dev4: [Question] = [
        Self.health("How much water have I had so far today?", "hydration.total_ml", .valueOnDate, date: "2026-12-20"),
        Self.health("What did my water come to on Tuesday?", "hydration.total_ml", .valueOnDate, date: "2026-12-15"),
        Self.health("Give me my mean water intake for the past 12 days.", "hydration.total_ml", .average, last: 12),
        Self.health("How often did I log more than 6 drinks?", "hydration.logs_count", .countAbove, threshold: 6),
        Self.health("What's the most I've eaten in a day, calorie-wise?", "nutrition.calories", .highest),
        Self.health("Calories three days ago?", "nutrition.calories", .valueOnDate, date: "2026-12-17"),
        Self.health("Protein total since December 14?", "nutrition.protein_g", .total, last: 7),
        Self.health("Smallest amount of carbs I ate in the last 8 days?", "nutrition.carbs_g", .lowest, last: 8),
        Self.health("What's my daily fat intake on average?", "nutrition.fat_g", .average),
        Self.health("How many steps did I manage on Nov 25?", "activity.steps", .valueOnDate, date: "2026-11-25"),
        Self.health("All my steps put together for the last couple of weeks?", "activity.steps", .total, last: 14),
        Self.health(
            "On how many days did I burn over 700 calories?",
            "activity.kcal_burned",
            .countAbove,
            threshold: 700
        ),
        Self.health("Biggest calorie burn this week?", "activity.kcal_burned", .highest, last: 7),
        Self.health(
            "How long did I exercise the day before yesterday?",
            "activity.active_min",
            .valueOnDate,
            date: "2026-12-18"
        ),
        Self.health("How did I sleep last night, in hours?", "sleep.hours", .valueOnDate, date: "2026-12-20"),
        Self.health("Average sleep over the last four nights?", "sleep.hours", .average, last: 4),
        Self.health(
            "How many nights had under 45 minutes of deep sleep?",
            "sleep.deep_min",
            .countBelow,
            threshold: 45
        ),
        Self.health("What's the lowest my readiness has dropped to?", "readiness.score", .lowest),
        Self.health("My HRV on the 10th of December?", "readiness.hrv_ms", .valueOnDate, date: "2026-12-10"),
        Self.health("Average weight between December 7 and December 20?", "body.weight_kg", .average, last: 14),
        Self.health("Combien de pas ai-je faits hier ?", "activity.steps", .valueOnDate, date: "2026-12-19"),
        Self.about("shops", "What is the best rating any shop has?", "rating", .highest),
        Self.about("shops", "How many shops took fewer than 400 orders?", "sales.orders", .countBelow, threshold: 400),
        Self.about("trips", "What does a flight cost me on average?", "flights.cost", .average),
    ].map { $0("dev") }

    private static let holdout: [Question] = [
        Self.health(
            "Did I hit my water goal yesterday? How much was it?",
            "hydration.total_ml",
            .valueOnDate,
            date: "2026-12-19"
        ),
        Self.health("Sum up my water for the past 6 days.", "hydration.total_ml", .total, last: 6),
        Self.health("Water on my driest day this month?", "hydration.total_ml", .lowest, last: 20),
        Self.health("How many separate drinks on Dec 8?", "hydration.logs_count", .valueOnDate, date: "2026-12-08"),
        Self.health(
            "How much food energy did I take in on Friday?",
            "nutrition.calories",
            .valueOnDate,
            date: "2026-12-18"
        ),
        Self.health("Average calories eaten, last two weeks?", "nutrition.calories", .average, last: 14),
        Self.health("Days I ate more than 2500 calories?", "nutrition.calories", .countAbove, threshold: 2500),
        Self.health("Top protein day in the last three weeks?", "nutrition.protein_g", .highest, last: 21),
        Self.health(
            "How many grams of carbs did I have on 2026-12-03?",
            "nutrition.carbs_g",
            .valueOnDate,
            date: "2026-12-03"
        ),
        Self.health("Do I usually walk enough? What's my average?", "activity.steps", .average),
        Self.health("Fewest steps in the last 9 days?", "activity.steps", .lowest, last: 9),
        Self.health("Step total since last Monday?", "activity.steps", .total, last: 7),
        Self.health("Energy burned by moving, all days added up?", "activity.kcal_burned", .total),
        Self.health(
            "How active was I five days ago, in minutes?",
            "activity.active_min",
            .valueOnDate,
            date: "2026-12-15"
        ),
        Self.health("What's the longest I've slept in the past 10 nights?", "sleep.hours", .highest, last: 10),
        Self.health("Nights below 5.5 hours of sleep?", "sleep.hours", .countBelow, threshold: 5.5),
        Self.health("Minutes of deep sleep on average this week?", "sleep.deep_min", .average, last: 7),
        Self.health("My readiness today?", "readiness.score", .valueOnDate, date: "2026-12-20"),
        Self.health("Typical heart rate variability?", "readiness.hrv_ms", .average),
        Self.health("What did the scale say on December 1st?", "body.weight_kg", .valueOnDate, date: "2026-12-01"),
        Self.health("Quanti passi ho fatto ieri?", "activity.steps", .valueOnDate, date: "2026-12-19"),
        Self.about("shops", "What did all the shops bring in together?", "sales.revenue", .total),
        Self.about("shops", "Average number of employees per shop?", "staff", .average),
        Self.about("trips", "What was the cheapest flight?", "flights.cost", .lowest),
    ].map { $0("holdout") }

    private static func about(
        _ result: String,
        _ text: String,
        _ column: String,
        _ operation: TableQuery.Operation,
        date: String? = nil,
        last: Int? = nil,
        threshold: Double? = nil
    ) -> (String) -> Question {
        let query = TableQuery(
            column: column,
            operation: operation,
            date: date,
            period: last.map { TableQuery.Period(count: $0, unit: .days) },
            threshold: threshold
        )
        return { Question(text: text, query: query, split: $0, result: result) }
    }

    private static func health(
        _ text: String,
        _ column: String,
        _ operation: TableQuery.Operation,
        date: String? = nil,
        last: Int? = nil,
        threshold: Double? = nil
    ) -> (String) -> Question {
        self.about("health", text, column, operation, date: date, last: last, threshold: threshold)
    }

    /// Thirty days, 2026-11-21 to 2026-12-20, the same on every run.
    private static func health() -> String {
        var state: UInt64 = 20_261_220
        func pick(_ range: ClosedRange<Int>) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return range.lowerBound + Int((state >> 33) % UInt64(range.count))
        }
        let days = (21...30).map { "2026-11-\($0)" } + (1...20).map { "2026-12-\($0 < 10 ? "0" : "")\($0)" }
        let rows = days.map { day in
            """
            {"date":"\(day)",
            "hydration":{"total_ml":\(pick(20...64) * 50),"goal_ml":2800,"logs_count":\(pick(3...9))},
            "nutrition":{"calories":\(pick(150...290) * 10),"goal_calories":2300,"protein_g":\(pick(60...160)),
            "goal_protein_g":120,"carbs_g":\(pick(120...340)),"fat_g":\(pick(35...95))},
            "activity":{"steps":\(pick(250...1450) * 10),"goal_steps":9000,"active_min":\(pick(5...95)),
            "kcal_burned":\(pick(150...900))},
            "sleep":{"hours":\(Double(pick(45...90)) / 10),"goal_hours":7.5,"deep_min":\(pick(20...110))},
            "readiness":{"score":\(pick(25...95)),"hrv_ms":\(pick(22...79))},
            "body":{"weight_kg":\(Double(pick(780...820)) / 10),"goal_weight_kg":76}}
            """
        }
        return #"{"result":{"days":["# + rows.joined(separator: ",\n") + "]}}"
    }
}
