import XCTest
@testable import gopro_demo

final class MockGoProSDKTests: XCTestCase {
    @MainActor
    func testScanConnectAndClaim() async throws {
        let sdk = MockGoProSDK()
        let cameras = try await sdk.scan(filter: nil)
        XCTAssertFalse(cameras.isEmpty, "Expected mock scan to return cameras")

        let connected = try await sdk.connect(to: try XCTUnwrap(cameras.first))
        XCTAssertEqual(connected.camera.model, .hero12)

        try await sdk.claimControl()
        let session = try await sdk.enableApAndConnect()
        XCTAssertEqual(session.baseURL.host, "10.5.5.9")
    }

    @MainActor
    func testSettingsUpdatePersists() async throws {
        let sdk = MockGoProSDK()
        let camera = try await XCTUnwrap(try await sdk.scan(filter: nil).first)
        _ = try await sdk.connect(to: camera)
        try await sdk.claimControl()

        try await sdk.setSetting(.frameRate, option: SettingOption(value: .int(120)))
        let value = try await sdk.getSetting(.frameRate)
        XCTAssertEqual(value, .int(120))
    }

    @MainActor
    func testMediaDownloadCreatesFile() async throws {
        let sdk = MockGoProSDK()
        let camera = try await XCTUnwrap(try await sdk.scan(filter: nil).first)
        _ = try await sdk.connect(to: camera)

        let media = try await sdk.fetchMediaList()
        let firstItem = try XCTUnwrap(media.first)
        let url = try await sdk.download(firstItem) { _ in }
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        try? FileManager.default.removeItem(at: url)
    }
}
