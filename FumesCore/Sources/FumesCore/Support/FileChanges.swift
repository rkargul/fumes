import Foundation

/// Reports when one file is replaced or rewritten.
///
/// Watches the folder rather than the file, because the bridge puts a new file
/// in place each time and a watch on the old one would go quiet. Other files in
/// the folder change too, so only a different file or modification date counts.
enum FileChanges {
    /// The folder is created when it is missing. The stream ends at once when it
    /// cannot be watched.
    static func of(_ file: URL) -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let folder = file.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let descriptor = open(folder.path, O_EVTONLY)
            guard descriptor >= 0 else { return continuation.finish() }

            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: descriptor, eventMask: .write, queue: DispatchQueue(label: "com.fumes.file-changes")
            )
            let last = LastSeen(Stamp(file))
            source.setEventHandler {
                // Gone is not a reading: disconnecting removes the file.
                if let stamp = Stamp(file), last.replace(with: stamp) { continuation.yield() }
            }
            source.setCancelHandler { close(descriptor) }
            continuation.onTermination = { _ in source.cancel() }
            source.resume()
        }
    }

    private struct Stamp: Equatable {
        let inode: UInt64
        let seconds: Int
        let nanoseconds: Int

        init?(_ file: URL) {
            var info = stat()
            guard stat(file.path, &info) == 0 else { return nil }
            inode = info.st_ino
            seconds = info.st_mtimespec.tv_sec
            nanoseconds = info.st_mtimespec.tv_nsec
        }
    }

    /// Only touched on the source's serial queue once the source is running.
    private final class LastSeen: @unchecked Sendable {
        private var stamp: Stamp?
        init(_ stamp: Stamp?) { self.stamp = stamp }

        func replace(with new: Stamp) -> Bool {
            defer { stamp = new }
            return stamp != new
        }
    }
}
