#if HALYARD_MLX
    #if canImport(MLXLMCommon)
        import Halyard
        import MLXLMCommon
        import XCTest
        @testable import HalyardMLX

        final class MLXEngineTests: XCTestCase {
            private let tooled = MLXModelCapabilities.qwen25Instruct1_5B4bit

            func testAutomaticPicksAppleWhenTypedToolsAreGiven() {
                XCTAssertTrue(tooled.supportsTools)
                XCTAssertEqual(
                    MLXProviders.resolve(.automatic, entry: tooled, hasTypedTools: true, appleAvailable: true),
                    .apple
                )
            }

            func testAutomaticKeepsHalyardWhenToolsCouldNotRunOnApplesPath() {
                // Tools passed only as definitions never run on a
                // Foundation Models path, so the model would lose them.
                XCTAssertEqual(
                    MLXProviders.resolve(.automatic, entry: tooled, hasTypedTools: false, appleAvailable: true),
                    .halyard
                )
            }

            func testAppleFallsBackToHalyardBelowTheSDK() {
                XCTAssertEqual(
                    MLXProviders.resolve(.apple, entry: tooled, hasTypedTools: true, appleAvailable: false),
                    .halyard
                )
                XCTAssertEqual(
                    MLXProviders.resolve(.automatic, entry: tooled, hasTypedTools: true, appleAvailable: false),
                    .halyard
                )
            }

            func testHalyardIsAlwaysHalyard() {
                XCTAssertEqual(
                    MLXProviders.resolve(.halyard, entry: tooled, hasTypedTools: true, appleAvailable: true),
                    .halyard
                )
            }

            func testRequestOptionsOverrideProviderDefaults() {
                let base = GenerateParameters(maxTokens: 2048, temperature: 0.6)
                let applied = MLXProvider.parameters(
                    base,
                    applying: Halyard.GenerationOptions(temperature: 0.2, topP: 0.9, maxTokens: 300)
                )
                XCTAssertEqual(applied.maxTokens, 300)
                XCTAssertEqual(applied.temperature, 0.2, accuracy: 0.0001)
                XCTAssertEqual(applied.topP, 0.9, accuracy: 0.0001)
            }

            func testRecommendedSamplingAndTemplateSwitchComeFromTheModel() throws {
                let model = MLXModelCapabilities(
                    id: "example/model",
                    displayName: "Example",
                    family: "example",
                    approximateDiskBytes: 1,
                    contextWindow: 4096,
                    supportsTools: true,
                    sampling: MLXSampling(temperature: 0.1, topK: 50, repetitionPenalty: 1.1),
                    turnsThinkingOff: true
                )
                let parameters = MLXProvider.parameters(for: model)
                XCTAssertEqual(parameters.temperature, 0.1, accuracy: 0.0001)
                XCTAssertEqual(parameters.topK, 50)
                XCTAssertEqual(try XCTUnwrap(parameters.repetitionPenalty), 1.1, accuracy: 0.0001)
                XCTAssertEqual(MLXProvider.templateContext(for: model)?["enable_thinking"] as? Bool, false)
            }

            func testModelsWithoutSettingsKeepTheLibraryDefaults() {
                let untouched = GenerateParameters()
                for entry in MLXModelCatalog.defaults where entry.sampling == nil {
                    let parameters = MLXProvider.parameters(for: entry)
                    XCTAssertEqual(parameters.temperature, untouched.temperature, entry.id)
                    XCTAssertEqual(parameters.topK, untouched.topK, entry.id)
                    XCTAssertEqual(parameters.repetitionPenalty, untouched.repetitionPenalty, entry.id)
                    XCTAssertNil(MLXProvider.templateContext(for: entry), entry.id)
                }
            }

            func testUnsetOptionsKeepProviderDefaults() {
                let base = GenerateParameters(maxTokens: 2048, temperature: 0.6)
                let applied = MLXProvider.parameters(base, applying: Halyard.GenerationOptions())
                XCTAssertEqual(applied.maxTokens, 2048)
                XCTAssertEqual(applied.temperature, 0.6, accuracy: 0.0001)
            }
        }
    #endif
#endif
