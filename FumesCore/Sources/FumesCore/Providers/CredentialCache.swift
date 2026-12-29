import Foundation

/// An in-memory cache for one provider's credential.
///
/// Shared by the authenticators, which differ only in how long a cached value
/// stays usable, so that is the one thing the owner supplies. Nothing here is
/// persisted: the value lives in memory and is dropped on `clear()`.
///
/// A value type meant to be held as actor state, so access is serialized by the
/// owning actor.
struct CredentialCache<Credential: Sendable>: Sendable {
    /// Whether a cached value is still usable: `(credential, readAt, now)`.
    typealias Freshness = @Sendable (Credential, Date, Date) -> Bool

    private var entry: (credential: Credential, readAt: Date)?
    private let isFresh: Freshness

    /// Bumped whenever a credential that is being read may no longer be wanted.
    ///
    /// Reads suspend, and an actor accepts other calls while one is suspended.
    /// A read records the generation it began in and hands it back to
    /// `store(_:readAt:startedIn:)`, so a read that began before a disconnect
    /// cannot put its result back afterwards.
    private(set) var generation = 0

    init(isFresh: @escaping Freshness) {
        self.isFresh = isFresh
    }

    /// A cache whose entries expire a fixed time after they were read.
    init(maxAge: TimeInterval) {
        self.init { _, readAt, now in now.timeIntervalSince(readAt) < maxAge }
    }

    /// The cached credential, if there is one and it is still fresh.
    func value(now: Date) -> Credential? {
        guard let entry, isFresh(entry.credential, entry.readAt, now) else { return nil }
        return entry.credential
    }

    /// Stores unconditionally.
    mutating func store(_ credential: Credential, readAt: Date) {
        entry = (credential, readAt)
    }

    /// Stores only when `generation` is still the one the read began in.
    /// - Returns: whether it was stored.
    @discardableResult
    mutating func store(_ credential: Credential, readAt: Date, startedIn: Int) -> Bool {
        guard startedIn == generation else { return false }
        entry = (credential, readAt)
        return true
    }

    /// Drops the cached value without affecting reads already in flight.
    mutating func clear() {
        entry = nil
    }

    /// Drops the cached value and discards the result of any read in flight.
    mutating func invalidate() {
        generation += 1
        entry = nil
    }

    /// Discards the result of any read in flight, keeping the cached value.
    mutating func advanceGeneration() {
        generation += 1
    }
}
