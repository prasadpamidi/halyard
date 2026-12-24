import Foundation

// MARK: - QueryResultTool

/// Works out one number from a saved tool result: a value on a date, the
/// highest, lowest, average or total, or how many rows are above or below
/// a number.
///
/// The model picks a column and an operation; `TableQuery` checks the
/// choice and does the arithmetic. `ToolResultPolicy` offers it under
/// every result that has rows of numbers, once it is registered.
///
/// On FoundationModels, register `FoundationModelsQueryResultTool` from
/// `HalyardApple` instead, which takes the question and has the model
/// choose from the result's own columns.
public struct QueryResultTool: Tool {
    // MARK: Lifecycle

    /// - Parameters:
    ///   - store: The store the policy saves to. Must be the same one,
    ///     or every reference reads as missing.
    ///   - timeZone: The user's: it decides which day a moment falls on.
    public init(
        store: any ToolResultStore = InMemoryToolResultStore.shared,
        timeZone: TimeZone = .current
    ) {
        self.store = store
        self.timeZone = timeZone
    }

    // MARK: Public

    public struct Input: Codable, Sendable {
        // MARK: Lifecycle

        public init(
            id: String,
            column: String,
            operation: String,
            date: String? = nil,
            last: Int? = nil,
            lastUnit: String? = nil,
            threshold: Double? = nil
        ) {
            self.id = id
            self.column = column
            self.operation = operation
            self.date = date
            self.last = last
            self.lastUnit = lastUnit
            self.threshold = threshold
        }

        // MARK: Public

        public let id: String
        public let column: String
        public let operation: String
        public let date: String?
        public let last: Int?
        public let lastUnit: String?
        public let threshold: Double?

        // MARK: Internal

        enum CodingKeys: String, CodingKey {
            case id
            case column
            case operation
            case date
            case last
            case lastUnit = "last_unit"
            case threshold
        }
    }

    public struct Output: Codable, Sendable, Equatable {
        // MARK: Lifecycle

        public init(answer: String) {
            self.answer = answer
        }

        // MARK: Public

        public let answer: String
    }

    public static let name = "query_result"
    public static let description = """
    Get an exact number from a saved tool result: a value on a date, the highest, lowest, average or \
    total, or how many rows are above or below a number. Use it instead of adding up or comparing rows.
    """

    public static var inputSchema: JSONSchema {
        .object(
            properties: [
                "id": .string(description: "The id the result says it is saved as."),
                "column": .string(description: "A number column of the result, as listed."),
                "operation": .string(
                    description: "What to work out.",
                    enumValues: TableQuery.Operation.allCases.map(\.rawValue)
                ),
                "date": .string(description: "YYYY-MM-DD, only for value_on_date."),
                "last": .integer(description: "Only for the newest rows: 2 for the last 2 weeks."),
                "last_unit": .string(
                    description: "The unit of last.",
                    enumValues: TableQuery.Period.Unit.allCases.map(\.rawValue)
                ),
                "threshold": .number(description: "Only for count_below and count_above."),
            ],
            required: ["id", "column", "operation"]
        )
    }

    /// The tables of the result saved as `id`, for a tool that asks for
    /// its query another way.
    public static func tables(of id: String, in store: any ToolResultStore) async throws -> ResultTables {
        guard let text = await store.text(id: id) else {
            throw ToolResultReadError.notFound(id)
        }
        guard let tables = ResultTables(text: text), tables.tables.contains(where: { !$0.numberColumns.isEmpty }) else {
            throw TableQueryError.noTables(id)
        }
        return tables
    }

    /// The answer for an id the model made up, or `nil` for one that may
    /// have been cleared from the store. Not an error: told to call the
    /// original tool again, Apple's model did so until it ran out of calls,
    /// over results short enough to have no id.
    public static func nothingSaved(as id: String) -> Output? {
        guard id.wholeMatch(of: /result-[0-9a-f]{8}/) == nil else {
            return nil
        }
        return Output(
            answer: "Nothing is saved as \"\(id)\", but the data you fetched is complete: a result that names no id is "
                + "shown whole. Answer the user from it now. Don't fetch it or ask for this again."
        )
    }

    public func call(_ input: Input, context _: ToolContext) async throws -> Output {
        let found: ResultTables
        do {
            found = try await Self.tables(of: input.id, in: self.store)
        } catch let error as ToolResultReadError {
            guard let answer = Self.nothingSaved(as: input.id) else {
                throw error
            }
            return answer
        }
        guard let operation = TableQuery.Operation(rawValue: input.operation) else {
            throw TableQueryError.unknownOperation(input.operation)
        }
        let unit = input.lastUnit.flatMap(TableQuery.Period.Unit.init) ?? .days
        let query = TableQuery(
            column: input.column,
            operation: operation,
            date: input.date.flatMap { $0.isEmpty ? nil : $0 },
            period: input.last.map { TableQuery.Period(count: $0, unit: unit) },
            threshold: input.threshold
        )
        return try Output(answer: query.answer(from: found.tables, timeZone: self.timeZone).text)
    }

    // MARK: Private

    private let store: any ToolResultStore
    private let timeZone: TimeZone
}
