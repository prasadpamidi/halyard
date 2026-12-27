#if HALYARD_MLX
    import Foundation
    import Halyard
    import MLXLMCommon
    import XCTest
    @testable import HalyardMLX

    /// What a model reads about a tool.
    final class MLXToolBridgeTests: XCTestCase {
        // MARK: Internal

        func testEveryFieldKeepsItsDescription() throws {
            let fields = try Self.fields([
                "city": .string(description: "City name"),
                "days": .integer(description: "How many days, 1 to 7"),
                "limit": .number(description: "At most"),
                "hourly": .boolean(description: "By the hour"),
                "tags": .array(items: .string(), description: "Labels"),
            ])
            XCTAssertEqual(fields["city"]?["description"] as? String, "City name")
            XCTAssertEqual(fields["days"]?["description"] as? String, "How many days, 1 to 7")
            XCTAssertEqual(fields["limit"]?["description"] as? String, "At most")
            XCTAssertEqual(fields["hourly"]?["description"] as? String, "By the hour")
            XCTAssertEqual(fields["tags"]?["description"] as? String, "Labels")
        }

        func testAnObjectThatTakesAnyFieldSaysSo() throws {
            let anything = JSONSchema.object(properties: [:], additionalProperties: true)
            let fields = try Self.fields(["args": .anyOf([anything, .null])])
            XCTAssertEqual(fields["args"]?["type"] as? String, "object")
            XCTAssertEqual(fields["args"]?["additionalProperties"] as? Bool, true)
            XCTAssertNil(fields["args"]?["properties"])
            XCTAssertNil(fields["args"]?["anyOf"])
        }

        func testAChoiceOfTypesKeepsThemAll() throws {
            let fields = try Self.fields(["when": .oneOf([.string(), .integer(), .null])])
            XCTAssertEqual(fields["when"]?["type"] as? String, "string")
            XCTAssertEqual((fields["when"]?["anyOf"] as? [[String: any Sendable]])?.count, 2)
        }

        // MARK: Private

        private static func fields(_ properties: [String: JSONSchema]) throws -> [String: [String: any Sendable]] {
            let definition = ToolDefinition(
                name: "tool",
                description: "Does it.",
                inputSchema: .object(properties: properties, required: []),
                outputSchema: nil
            )
            let spec = try XCTUnwrap(MLXToolBridge.toolSpecs(fromDefinitions: [definition])?.first)
            let function = try XCTUnwrap(spec["function"] as? [String: any Sendable])
            let parameters = try XCTUnwrap(function["parameters"] as? [String: any Sendable])
            return try XCTUnwrap(parameters["properties"] as? [String: [String: any Sendable]])
        }
    }
#endif
