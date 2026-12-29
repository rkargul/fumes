/// The name of the app's own folder inside Application Support.
///
/// Written once because two things must agree on it: `UsageCache` reads and
/// writes the cache file there, and `LegacyMigration` copies the previous
/// install's files into it. They each spelled it out before, so they agreed only
/// by coincidence, and a typo in either would have quietly stranded a user's
/// cached usage in a folder nothing reads.
///
/// Deliberately not derived from the product's display name in the app layer.
/// This is a path real users already have data sitting in, so renaming the
/// product must not move it.
enum SupportDirectory {
    static let name = "Fumes"
}
