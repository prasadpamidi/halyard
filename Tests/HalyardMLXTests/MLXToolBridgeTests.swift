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

        func testACallToAToolThatWasNotOfferedStillReachesTheAgent() {
            let unknown = RejectedToolCall(
                reason: .undeclaredTool,
                format: .json,
                toolName: "send_mail",
                rawText: ""
            )
            XCTAssertEqual(MLXToolBridge.halyardToolCall(from: unknown)?.name, "send_mail")
            let garbled = RejectedToolCall(reason: .malformedSyntax, format: .json, rawText: "{")
            XCTAssertNil(MLXToolBridge.halyardToolCall(from: garbled))
        }

        func testArgumentsGetTheTypesTheToolDeclares() throws {
            let definition = ToolDefinition(
                name: "delete_task",
                description: "Deletes it.",
                inputSchema: .object(properties: [
                    "id": .integer(),
                    "title": .string(),
                    "args": .object(properties: [:], additionalProperties: true),
                ]),
                outputSchema: nil
            )
            let processor = ToolCallProcessor(
                format: .xmlFunction,
                tools: MLXToolBridge.toolSpecs(fromDefinitions: [definition])
            )
            _ = processor.processChunk(
                "<tool_call><function=delete_task><parameter=id>2</parameter>"
                    + "<parameter=title>42</parameter>"
                    + "<parameter=args>{\"days\": 7}</parameter></function></tool_call>"
            )
            processor.processEOS()
            let call = try XCTUnwrap(processor.toolCalls.first)
            XCTAssertEqual(MLXToolBridge.halyardToolCall(from: call).arguments, .object([
                "id": .integer(2),
                "title": .string("42"),
                "args": .object(["days": .integer(7)]),
            ]))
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
