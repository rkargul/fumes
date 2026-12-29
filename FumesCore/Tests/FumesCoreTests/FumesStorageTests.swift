import XCTest
@testable import FumesCore

/// The folder Settings offers to reveal has to be the folder the data is in.
final class FumesStorageTests: XCTestCase {

    func testTheCacheLivesInTheDirectoryWeReveal() {
        XCTAssertEqual(
            UsageCache.defaultFileURL().deletingLastPathComponent().standardizedFileURL,
            FumesStorage.directoryURL.standardizedFileURL
        )
    }

    func testTheDirectoryIsUnderApplicationSupport() {
        let directory = FumesStorage.directoryURL
        XCTAssertEqual(directory.lastPathComponent, SupportDirectory.name)
        XCTAssertEqual(
            directory.deletingLastPathComponent().lastPathComponent,
            "Application Support"
        )
    }
}
