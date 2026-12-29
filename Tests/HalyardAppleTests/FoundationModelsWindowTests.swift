#if canImport(FoundationModels)
    import Halyard
    import XCTest
    @testable import HalyardApple

    @available(iOS 26.0, macOS 26.0, *)
    final class FoundationModelsWindowTests: XCTestCase {
        func testAWindowTooSmallToBeRealIsNotUsed() {
            for reported in [0, 1000, 4095] {
                let capabilities = ProviderCapabilities.foundationModels(window: reported)
                XCTAssertEqual(capabilities.effectiveContextTokens, 4096)
                XCTAssertEqual(capabilities.maxContextTokens, 4096)
            }
        }

        func testARealWindowIsKept() {
            for reported in [4096, 8192] {
                XCTAssertEqual(
                    ProviderCapabilities.foundationModels(window: reported).effectiveContextTokens,
                    reported
                )
            }
        }
    }
#endif
