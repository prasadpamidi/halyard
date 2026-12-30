#if HALYARD_MLX
    #if canImport(MLXLMCommon)
        import MLXLMCommon
        import XCTest
        @testable import Halyard
        @testable import HalyardMLX

        final class Gemma4ToolCallStreamParserTests: XCTestCase {
            // MARK: Internal

            // MARK: - Single-chunk happy path

            func testParsesSingleStringArgument() {
                var parser = Gemma4ToolCallStreamParser()
                let events = parser.process(
                    #"<|tool_call>call:remember_fact{text:<|"|>my name is Prasad<|"|>}<tool_call|>"#
                )
                XCTAssertEqual(events.count, 1)
                guard case let .toolCall(call) = events[0] else {
                    XCTFail("expected toolCall event, got \(events)")
                    return
                }
                XCTAssertEqual(call.name, "remember_fact")
                XCTAssertEqual(call.arguments, .object(["text": .string("my name is Prasad")]))
            }

            func testParsesMixedArgumentTypes() {
                let tool = ToolDefinition(
                    name: "set",
                    description: "Sets something.",
                    inputSchema: .object(
                        properties: [
                            "name": .string(), "count": .integer(), "enabled": .boolean(), "ratio": .number()
                        ],
                        required: []
                    )
                )
                XCTAssertEqual(
                    Self.arguments(#"set{name:<|"|>x<|"|>,count:42,enabled:true,ratio:1.5}"#, tools: [tool]),
                    ["name": .string("x"), "count": .integer(42), "enabled": .bool(true), "ratio": .number(1.5)]
                )
            }

            // MARK: - Quotes

            func testAStringInOrdinaryQuotesLosesThem() {
                XCTAssertEqual(
                    Self.arguments(#"calculator{expression: "84.50 * 1.15 / 3"}"#),
                    ["expression": .string("84.50 * 1.15 / 3")]
                )
                XCTAssertEqual(
                    Self.arguments(#"add{title:"Call \"Sam\", then {rest}",done:"no"}"#),
                    ["title": .string(#"Call "Sam", then {rest}"#), "done": .string("no")]
                )
                XCTAssertEqual(Self.arguments(#"open{path:"C:\work"}"#), ["path": .string(#"C:\work"#)])
            }

            func testQuotesBetweenMarkersStay() {
                XCTAssertEqual(
                    Self.arguments(#"find{text:<|"|>"exact words", {x}<|"|>,in:"notes"}"#),
                    ["text": .string(#""exact words", {x}"#), "in": .string("notes")]
                )
            }

            func testQuotesInsideTextStay() {
                XCTAssertEqual(
                    Self.arguments(#"find{text:"a" or "b"}"#),
                    ["text": .string(#""a" or "b""#)]
                )
            }

            func testObjectsAndListsAreRead() {
                XCTAssertEqual(
                    Self.arguments(#"plan{days:[<|"|>Mon<|"|>,"Tue",3],at:{city:"Oslo",<|"|>zip<|"|>:<|"|>0150<|"|>},no:[]}"#),
                    [
                        "days": .array([.string("Mon"), .string("Tue"), .integer(3)]),
                        "at": .object(["city": .string("Oslo"), "zip": .string("0150")]),
                        "no": .array([])
                    ]
                )
            }

            /// The tool's own definition decides what a value is.
            func testValuesGetTheTypesTheToolDeclares() {
                XCTAssertEqual(
                    Self.arguments(#"add{zip:0150,note:true,count:"3",size:<|"|>4<|"|>,code:"0150"}"#, tools: [Self.addTool]),
                    [
                        "zip": .string("0150"),
                        "note": .string("true"),
                        "count": .integer(3),
                        "size": .integer(4),
                        "code": .string("0150")
                    ]
                )
            }

            func testACallMissingOnlyItsEndMarkerIsRead() {
                var parser = Gemma4ToolCallStreamParser()
                XCTAssertTrue(parser.process(#"<|tool_call>call:open{path:"a"}"#).isEmpty)
                guard case let .toolCall(call) = parser.flush().first else {
                    XCTFail("expected toolCall")
                    return
                }
                XCTAssertEqual(call.arguments, .object(["path": .string("a")]))
            }

            func testACallWithoutArguments() {
                XCTAssertEqual(Self.arguments("get_today{}"), [:])
            }

            /// The library must hand Gemma 4's calls on as text. If it reads
            /// them first, the reader tested here never sees them.
            func testTheLibraryLeavesTheCallAlone() throws {
                let entry = MLXModelCapabilities.gemma4E4BInstruct4bit
                let processor = try ToolCallProcessor(format: XCTUnwrap(entry.formatLeavingCallsUnread))
                let reply = #"One moment. <|tool_call>call:calculator{expression: "84.50 * 1.15 / 3"}<tool_call|>"#
                // A character at a time, the hardest way to split it.
                let text = reply.compactMap { processor.processChunk(String($0)) }.joined()
                XCTAssertEqual(text, reply)
                XCTAssertTrue(processor.toolCalls.isEmpty)
                XCTAssertTrue(processor.rejectedToolCalls.isEmpty)
            }

            // MARK: - Streaming edge cases

            func testHandlesMarkerSplitAcrossChunks() {
                var parser = Gemma4ToolCallStreamParser()
                let chunks = [
                    "Sure, calling tool: ",
                    "<|tool",
                    "_call>call:rem",
                    "ember_fact{text:<|\"|>hi<|\"|>}<too",
                    "l_call|> done."
                ]
                var collected: [Gemma4ToolCallStreamParser.Event] = []
                for chunk in chunks {
                    collected.append(contentsOf: parser.process(chunk))
                }
                collected.append(contentsOf: parser.flush())

                let toolCalls = collected.compactMap { event -> Halyard.ToolCall? in
                    if case let .toolCall(call) = event {
                        call
                    } else {
                        nil
                    }
                }
                XCTAssertEqual(toolCalls.count, 1)
                XCTAssertEqual(toolCalls.first?.name, "remember_fact")
                XCTAssertEqual(toolCalls.first?.arguments, .object(["text": .string("hi")]))

                // Text that came before the marker and after the close
                // marker should be preserved as text deltas.
                let text = Self.joinedTextDeltas(collected)
                XCTAssertTrue(text.contains("Sure, calling tool:"), "got: \(text)")
                XCTAssertTrue(text.contains("done."), "got: \(text)")
            }

            func testTextOnlyChunksPassThroughWithoutHoldingTrailingChars() {
                var parser = Gemma4ToolCallStreamParser()
                let events = parser.process("Hello world. ")
                // Holds back N-1 = 11 chars (length of "<|tool_call>" - 1).
                // So the first ~14 chars get yielded, the trailing 11 stay buffered.
                let text = Self.joinedTextDeltas(events)
                XCTAssertFalse(text.isEmpty)
                XCTAssertTrue("Hello world. ".hasPrefix(text), "yielded \(text)")

                let final = Self.joinedTextDeltas(parser.flush())
                XCTAssertEqual(text + final, "Hello world. ")
            }

            func testIncompleteToolCallAtEndOfStreamIsDropped() {
                var parser = Gemma4ToolCallStreamParser()
                _ = parser.process("<|tool_call>call:foo{ text:<|\"|>incomplete")
                let trailing = parser.flush()
                // No tool call should be emitted; partial buffer is dropped.
                XCTAssertTrue(trailing.allSatisfy { event in
                    if case .toolCall = event {
                        false
                    } else {
                        true
                    }
                })
            }

            // MARK: - Malformed input

            func testReturnsNoToolCallWhenInteriorMissingCallPrefix() {
                var parser = Gemma4ToolCallStreamParser()
                let events = parser.process("<|tool_call>not_a_call_format<tool_call|>")
                let calls = events.compactMap { event -> Halyard.ToolCall? in
                    if case let .toolCall(call) = event {
                        call
                    } else {
                        nil
                    }
                }
                XCTAssertTrue(calls.isEmpty)
            }

            func testTwoToolCallsInSameStream() {
                var parser = Gemma4ToolCallStreamParser()
                let events = parser.process(
                    #"<|tool_call>call:a{x:1}<tool_call|> and <|tool_call>call:b{y:2}<tool_call|>"#
                )
                let calls = events.compactMap { event -> Halyard.ToolCall? in
                    if case let .toolCall(call) = event {
                        call
                    } else {
                        nil
                    }
                }
                XCTAssertEqual(calls.map(\.name), ["a", "b"])
            }

            // MARK: Private

            // MARK: - Helpers

            private static let addTool = ToolDefinition(
                name: "add",
                description: "Adds something.",
                inputSchema: .object(
                    properties: [
                        "zip": .string(), "note": .string(), "code": .string(),
                        "count": .integer(), "size": .integer()
                    ],
                    required: []
                )
            )

            private static func arguments(
                _ call: String,
                tools: [ToolDefinition] = []
            ) -> [String: Halyard.JSONValue]? {
                var parser = Gemma4ToolCallStreamParser(tools: MLXToolBridge.toolSpecs(fromDefinitions: tools))
                guard case let .toolCall(call) = parser.process("<|tool_call>call:\(call)<tool_call|>").first,
                      case let .object(arguments) = call.arguments
                else {
                    return nil
                }
                return arguments
            }

            private static func joinedTextDeltas(
                _ events: [Gemma4ToolCallStreamParser.Event]
            ) -> String {
                let parts = events.compactMap { event -> String? in
                    if case let .textDelta(text) = event {
                        text
                    } else {
                        nil
                    }
                }
                return parts.joined()
            }
        }
    #endif
#endif
