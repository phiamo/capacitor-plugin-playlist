import XCTest
@testable import PlaylistPlugin

final class CapacitorPublicAssetTests: XCTestCase {

    func testRelativePathMapsUnderPublic() {
        XCTAssertEqual(CapacitorPublicAsset.bundledRelativePath("assets/sounds/a.mp3"), "assets/sounds/a.mp3")
        XCTAssertEqual(CapacitorPublicAsset.bundledRelativePath("/assets/sounds/a.mp3"), "assets/sounds/a.mp3")
        XCTAssertEqual(CapacitorPublicAsset.bundledRelativePath("./assets/sounds/a.mp3"), "assets/sounds/a.mp3")
    }

    func testQueuedPlaceholderIsNotRewritten() {
        XCTAssertNil(CapacitorPublicAsset.bundledRelativePath("https://localhost/queued"))
        let url = CapacitorPublicAsset.resolve("https://localhost/queued")
        XCTAssertEqual(url?.absoluteString, "https://localhost/queued")
    }

    func testSchemedUrlsAreUnchanged() {
        XCTAssertNil(CapacitorPublicAsset.bundledRelativePath("https://example.com/a.mp3"))
        XCTAssertNil(CapacitorPublicAsset.bundledRelativePath("file:///tmp/a.mp3"))
        XCTAssertNil(CapacitorPublicAsset.bundledRelativePath("asset:///public/a.mp3"))
        XCTAssertNil(CapacitorPublicAsset.bundledRelativePath("https://localhost/assets/sounds/a.mp3"))
    }

    func testParentSegmentIsRejected() {
        XCTAssertNil(CapacitorPublicAsset.bundledRelativePath("assets/../sounds/a.mp3"))
        let url = CapacitorPublicAsset.resolve("assets/../sounds/a.mp3")
        XCTAssertEqual(url?.absoluteString, "assets/../sounds/a.mp3")
    }

    func testRelativePathBecomesFileURLWhenFileExists() {
        let publicRoot = URL(fileURLWithPath: "/tmp/public", isDirectory: true)
        let url = CapacitorPublicAsset.resolve(
            "assets/sounds/a.mp3",
            publicRoot: publicRoot,
            fileExists: { $0.hasSuffix("public/assets/sounds/a.mp3") }
        )
        XCTAssertEqual(url?.isFileURL, true)
        XCTAssertEqual(url?.path, "/tmp/public/assets/sounds/a.mp3")
    }

    func testMissingFileKeepsOriginal() {
        let url = CapacitorPublicAsset.resolve(
            "assets/sounds/missing.mp3",
            publicRoot: URL(fileURLWithPath: "/tmp/public", isDirectory: true),
            fileExists: { _ in false }
        )
        XCTAssertEqual(url?.absoluteString, "assets/sounds/missing.mp3")
    }
}
