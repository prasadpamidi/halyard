#if canImport(FoundationModels)

    import Halyard
    @testable import HalyardApple
    import Foundation
    import FoundationModels
    import XCTest

    /// G1g: `SchemaBridgeTool` types a tool's arguments from its schema.
    @available(iOS 26.0, macOS 26.0, *)
    final class SchemaBridgeToolTests: XCTestCase {
        func testRichSchemasBuildWithoutFallingBack() {
            let schema = JSONSchema.object(
                properties: [
                    "city": .string(description: "The city"),
                    "units": .string(enumValues: ["c", "f"]),
                    "days": .integer(),
                    "detailed": .boolean(),
                    "places": .array(items: .object(properties: ["name": .string()], required: ["name"])),
                    "where": .oneOf([.object(properties: ["lat": .number()]), .string()]),
                ],
                required: ["city"]
            )
            let built = SchemaBridgeTool.generationSchema(
                for: ToolDefinition(name: "hub__get-weather", description: "Weather.", inputSchema: schema)
            )
            let text = String(describing: built)
            XCTAssertFalse(text.contains(SchemaBridgeTool.fallbackField), text)
        }

        func testGeneratedFieldsBecomeTheArguments() throws {
            let content = try GeneratedContent(json: #"{"city":"Dublin","days":2}"#)
            let schema = JSONSchema.object(properties: ["city": .string(), "days": .integer()], required: ["city"])
            XCTAssertEqual(
                SchemaBridgeTool.arguments(from: content, schema: schema),
                .object(["city": .string("Dublin"), "days": .integer(2)])
            )
        }

        func testFallbackStringIsDecoded() throws {
            let content = try GeneratedContent(json: #"{"argumentsJSON":"{\"city\":\"Dublin\"}"}"#)
            let schema = JSONSchema.object(properties: ["city": .string()], required: ["city"])
            XCTAssertEqual(SchemaBridgeTool.arguments(from: content, schema: schema), .object(["city": .string("Dublin")]))
        }

        /// An object that names no fields used to build as one with no
        /// fields, so the model could only send `{}`.
        func testFreeFormObjectTakesNamedValues() throws {
            let schema = try Self.schema(#"""
            {"type":"object","required":["capability"],"properties":{
              "capability":{"type":"string"},
              "args":{"anyOf":[{"type":"object","additionalProperties":true},{"type":"null"}]}}}
            """#)
            let definition = ToolDefinition(name: "check", description: "Run it.", inputSchema: schema)
            let built = try Self.json(SchemaBridgeTool.generationSchema(for: definition))
            XCTAssertTrue(built.contains(#""name""#) && built.contains(#""value""#), built)
            XCTAssertFalse(built.contains(SchemaBridgeTool.fallbackField), built)

            let content = try GeneratedContent(json: #"""
            {"capability":"history","args":[
              {"name":"start_date","value":"2026-11-23"},{"name":"limit","value":100},{"name":"","value":1}]}
            """#)
            XCTAssertEqual(
                SchemaBridgeTool.arguments(from: content, schema: schema),
                .object([
                    "capability": .string("history"),
                    "args": .object(["start_date": .string("2026-11-23"), "limit": .integer(100)]),
                ])
            )
        }

        func testFreeFormObjectsAreFoundInsideListsAndObjects() throws {
            let schema = try Self.schema(#"""
            {"type":"object","properties":{"operations":{"type":"array","items":{
              "type":"object","properties":{"id":{"type":"string"},"args":{"type":"object"}}}}}}
            """#)
            let content = try GeneratedContent(json: #"""
            {"operations":[{"id":"log","args":[{"name":"meal","value":"Quinoa"}]},{"id":"none","args":[]}]}
            """#)
            XCTAssertEqual(
                SchemaBridgeTool.arguments(from: content, schema: schema),
                .object([
                    "operations": .array([
                        .object(["id": .string("log"), "args": .object(["meal": .string("Quinoa")])]),
                        .object(["id": .string("none"), "args": .object([:])]),
                    ]),
                ])
            )
        }

        /// A list the tool itself declares with these field names is the
        /// tool's own, and stays a list.
        /// The model fills fields in order, so what goes in the arguments
        /// has to come after the action they are for.
        func testFreeFormFieldsComeLast() throws {
            let schema = try Self.schema("""
            {"type":"object","properties":{"args":{"type":"object","additionalProperties":true},
            "capability":{"type":"string"}},"required":["capability"]}
            """)
            let json = try Self.json(GenerationSchema(
                root: SchemaBridgeTool.argumentsSchema(for: schema, name: "Check"),
                dependencies: []
            ))
            let order = try XCTUnwrap(json.range(of: #""x-order":\["capability","args"\]"#, options: .regularExpression), json)
            XCTAssertFalse(order.isEmpty)
        }

        func testDeclaredNameValueListIsUntouched() throws {
            let schema = try Self.schema(#"""
            {"type":"object","properties":{"headers":{"type":"array","items":{
              "type":"object","properties":{"name":{"type":"string"},"value":{"type":"string"}}}}}}
            """#)
            let content = try GeneratedContent(json: #"{"headers":[{"name":"a","value":"b"}]}"#)
            XCTAssertEqual(
                SchemaBridgeTool.arguments(from: content, schema: schema),
                .object(["headers": .array([.object(["name": .string("a"), "value": .string("b")])])])
            )
        }

        /// "or null" is a field that can be left out, not one that also
        /// takes a string.
        func testNullableFieldOffersOnlyItsType() throws {
            let schema = try Self.schema(#"""
            {"type":"object","properties":{"limit":{"anyOf":[{"type":"integer"},{"type":"null"}]}}}
            """#)
            let definition = ToolDefinition(name: "list", description: "List.", inputSchema: schema)
            let built = try Self.json(SchemaBridgeTool.generationSchema(for: definition))
            XCTAssertTrue(built.contains(#""integer""#), built)
            XCTAssertFalse(built.contains(#""string""#), built)
        }

        func testCallRunsTheToolAndReportsIt() async throws {
            let reported = Reported()
            let tool = AnyTool(
                definition: ToolDefinition(
                    name: "get_weather",
                    description: "Weather.",
                    inputSchema: .object(properties: ["city": .string()], required: ["city"])
                )
            ) { arguments, _ in
                .object(["echo": arguments])
            }
            let bridge = SchemaBridgeTool(tool) { reported.add($0) }
            let output = try await bridge.call(arguments: GeneratedContent(json: #"{"city":"Lisbon"}"#))
            XCTAssertTrue(output.contains("Lisbon"), output)
            XCTAssertEqual(reported.count, 1)
        }

        /// A failing tool's error is thrown on, so the pipeline sees a
        /// failure, and the call is still reported as failed.
        func testFailureIsThrownAndReported() async throws {
            let reported = Reported()
            let tool = AnyTool(
                definition: ToolDefinition(
                    name: "get_weather",
                    description: "Weather.",
                    inputSchema: .object(properties: ["city": .string()], required: ["city"])
                )
            ) { _, _ in
                throw AgentError.timeout(.seconds(1))
            }
            let bridge = SchemaBridgeTool(tool) { reported.add($0) }
            do {
                _ = try await bridge.call(arguments: GeneratedContent(json: #"{"city":"Lisbon"}"#))
                XCTFail("expected the tool's error")
            } catch {}
            XCTAssertEqual(reported.count, 1)
        }

        private static func schema(_ json: String) throws -> JSONSchema {
            try JSONDecoder().decode(JSONSchema.self, from: Data(json.utf8))
        }

        private static func json(_ schema: GenerationSchema) throws -> String {
            try XCTUnwrap(String(bytes: JSONEncoder().encode(schema), encoding: .utf8))
        }

        private final class Reported: @unchecked Sendable {
            private let lock = NSLock()
            private var events: [ProviderEvent] = []

            var count: Int {
                self.lock.lock()
                defer { self.lock.unlock() }
                return self.events.count
            }

            func add(_ event: ProviderEvent) {
                self.lock.lock()
                self.events.append(event)
                self.lock.unlock()
            }
        }
    }

#endif
