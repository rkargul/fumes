import XCTest
@testable import FumesCore

/// `CredentialCache` is shared by the authenticators that hold a credential in
/// memory (GitHub's now). Its generation guard is what stops a read that began
/// before a disconnect from putting the credential back afterwards.
final class CredentialCacheTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    func testValueIsReturnedWhileFreshAndNotAfter() {
        var cache = CredentialCache<String>(maxAge: 60)
        cache.store("token", readAt: t0)
        XCTAssertEqual(cache.value(now: t0.addingTimeInterval(59)), "token")
        XCTAssertNil(cache.value(now: t0.addingTimeInterval(61)))
    }

    func testClearDropsTheValue() {
        var cache = CredentialCache<String>(maxAge: 60)
        cache.store("token", readAt: t0)
        cache.clear()
        XCTAssertNil(cache.value(now: t0))
    }

    func testAReadStartedBeforeInvalidationIsNotStored() {
        var cache = CredentialCache<String>(maxAge: 60)
        let began = cache.generation
        cache.invalidate()
        XCTAssertFalse(cache.store("stale", readAt: t0, startedIn: began))
        XCTAssertNil(cache.value(now: t0))
        XCTAssertTrue(cache.store("fresh", readAt: t0, startedIn: cache.generation))
        XCTAssertEqual(cache.value(now: t0), "fresh")
    }

    func testAdvancingTheGenerationKeepsTheCachedValue() {
        var cache = CredentialCache<String>(maxAge: 60)
        cache.store("token", readAt: t0)
        let began = cache.generation
        cache.advanceGeneration()
        XCTAssertFalse(cache.store("other", readAt: t0, startedIn: began))
        XCTAssertEqual(cache.value(now: t0), "token")
    }

    func testCustomFreshnessReceivesTheCredential() {
        var cache = CredentialCache<Int>(isFresh: { credential, _, _ in credential > 0 })
        cache.store(0, readAt: t0)
        XCTAssertNil(cache.value(now: t0))
        cache.store(1, readAt: t0)
        XCTAssertEqual(cache.value(now: t0), 1)
    }
}
