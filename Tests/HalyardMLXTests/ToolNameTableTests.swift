#if HALYARD_MLX
    #if canImport(MLXLMCommon)
        import XCTest
        @testable import HalyardMLX

        final class ToolNameTableTests: XCTestCase {
            /// Every single letter, a few longer pieces, and the marker.
            private let vocabulary = [
                "<|tool_call>", "call", ":", "{", "{}", "_", "get", "get_", "list", "today", "task", "tasks", "s",
                "history",
            ] + "abcdefghijklmnopqrstuvwxyz".map(String.init).filter { $0 != "s" }

            func testOnlyOfferedNamesCanBeSpelled() throws {
                let table = try XCTUnwrap(self.table(["get_today", "list_tasks"]))
                XCTAssertTrue(self.allows(["call", ":", "get", "_", "today", "{"], in: table))
                XCTAssertTrue(self.allows(["call", ":", "get_", "today", "{}"], in: table))
                XCTAssertTrue(self.allows(["call", ":", "list", "_", "task", "s", "{"], in: table))
                XCTAssertFalse(self.allows(["call", ":", "get", "_", "history"], in: table))
                XCTAssertFalse(self.allows(["call", ":", "list", "_", "task", "{"], in: table))
                XCTAssertFalse(self.allows(["get"], in: table))
            }

            func testANameThatStartsAnotherCanStopOrGoOn() throws {
                let table = try XCTUnwrap(self.table(["list", "list_tasks"]))
                XCTAssertTrue(self.allows(["call", ":", "list", "{"], in: table))
                XCTAssertTrue(self.allows(["call", ":", "list", "_", "tasks", "{"], in: table))
                XCTAssertFalse(self.allows(["call", ":", "list", "s"], in: table))
            }

            func testTextAndArgumentsAreNotLimited() throws {
                let table = try XCTUnwrap(self.table(["list"]))
                XCTAssertEqual(table.rows[0], [.init(token: 0, next: 1)])
                let end = table.rows.flatMap(\.self).filter { $0.token == self.id("{") }
                XCTAssertEqual(end.map(\.next), [0])
            }

            func testANameTheVocabularyCannotSpellLiftsTheLimit() {
                XCTAssertNil(self.table(["list", "météo"]))
                XCTAssertNil(self.table([]))
            }

            func testAnUnknownMarkerLiftsTheLimit() {
                XCTAssertNil(ToolNameTable(names: ["list"], opening: .lfm2, tokenID: self.id))
            }

            private func id(_ text: String) -> Int? {
                self.vocabulary.firstIndex(of: text)
            }

            private func table(_ names: [String]) -> ToolNameTable? {
                ToolNameTable(names: names, opening: .gemma4, tokenID: self.id)
            }

            /// Whether the model could write `pieces` right after the marker.
            private func allows(_ pieces: [String], in table: ToolNameTable) -> Bool {
                var state = 1
                for piece in pieces {
                    guard let step = table.rows[state].first(where: { $0.token == self.id(piece) }) else {
                        return false
                    }
                    state = step.next
                }
                return true
            }
        }
    #endif
#endif
