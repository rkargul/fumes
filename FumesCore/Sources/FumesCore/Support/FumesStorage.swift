import Foundation

/// The directory this app keeps its files in, nameable from the app target.
///
/// `UsageCache` builds its path from the same `SupportDirectory.name`, so the
/// folder Settings reveals is provably the folder the data is in. The app
/// target cannot see `SupportDirectory` (it is internal to FumesCore), which is
/// the only reason this exists.
public enum FumesStorage {
    /// Where the files live. Deliberately does not create it:
    /// `LegacyMigration` treats the directory's existence as evidence of a
    /// previous install, so naming it must not be a way of bringing it into
    /// being. Whoever needs it to exist creates it at the point of use.
    public static var directoryURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(SupportDirectory.name, isDirectory: true)
    }
}
