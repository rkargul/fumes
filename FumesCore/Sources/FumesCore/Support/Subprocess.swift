import Darwin
import Foundation

/// Runs a short-lived command line tool off Swift concurrency's cooperative pool.
///
/// Every call site shells out to a developer tool that is normally instant but
/// has no obligation to be. Running that on the cooperative pool would tie up one
/// of a small number of threads, and none of the call sites had a timeout, so a
/// wedged `gh` or `claude` would block until the app quit.
///
/// The timeout is enforced by the reading loop itself, which waits with `poll`
/// against a deadline, rather than by a blocking read and a watchdog. A blocking
/// read only returns once every holder of the pipe has closed it, and a tool's
/// descendants inherit it: a shell that left `sleep 30 &` behind kept the read,
/// and the caller, waiting long after the tool itself was gone.
///
/// Tools are started with `posix_spawn` rather than `Process`, for two things
/// `Process` cannot do. It puts the tool in a process group of its own, so the
/// timeout can stop everything the tool started and not only the tool. And it
/// leaves reaping to this file, so waiting for a killed tool to exit is bounded
/// here rather than inside `waitUntilExit`, which has no timeout at all.
///
/// Stopping is thorough. The tool is not reaped when it exits, only noticed
/// (`waitid` with `WNOWAIT`), so it stays a zombie and its process group ID
/// cannot be reused until `stop` has signalled the whole group. `stop` always
/// finishes with SIGKILL to the group, so a member that ignores SIGTERM, or
/// outlives a leader that already exited, does not survive it. A tool that
/// exits on its own is not followed: `run` does not signal its group.
///
/// Output is capped, so a tool that writes without pause cannot fill memory
/// before its timeout.
///
/// A descendant that moves itself into another group or session, as a daemon
/// does, is out of reach. It no longer holds anything up, though: the loop ends
/// at the deadline whoever still has the pipe open.
enum Subprocess {
    /// Concurrent, so tools run side by side, and the rare background reap
    /// below is not queued behind them.
    private static let queue = DispatchQueue(
        label: "com.fumes.subprocess", attributes: .concurrent
    )

    /// How long a tool gets to exit after SIGTERM before it is sent SIGKILL.
    static let terminationGrace: TimeInterval = 1

    /// How long to wait for a tool to disappear after SIGKILL. Only a process
    /// stuck inside the kernel outlives this, and it is then reaped in the
    /// background rather than waited on.
    fileprivate static let killWait: TimeInterval = 2

    /// The longest the reading loop sleeps between checks on whether the tool
    /// has exited. A tool whose descendants keep its output open never closes
    /// the pipe, so its exit has to be noticed some other way.
    private static let pollSliceMilliseconds = 50

    /// The most `run` keeps of a tool's output.
    static let runOutputLimit = 1 << 20

    /// The most `exchange` buffers, lines and the unfinished line together.
    static let exchangeOutputLimit = 4 << 20

    /// The first of `candidates` that exists, is executable, and is trustworthy
    /// enough to run.
    ///
    /// Some candidates live in directories the user can write to, such as
    /// `~/.local/bin`, so a file there is only used when it belongs to this user
    /// or root and nobody else can modify it. Symlinks are resolved first, since
    /// it is the target that runs.
    static func firstExecutable(among candidates: [String]) -> String? {
        candidates.first { path in
            guard FileManager.default.isExecutableFile(atPath: path) else { return false }
            guard isTrusted(path) else {
                Log.app.notice("Ignoring \(toolName(path), privacy: .public): not owned by this user or root, or writable by others")
                return false
            }
            return true
        }
    }

    private static func isTrusted(_ path: String) -> Bool {
        var info = stat()
        guard stat(path, &info) == 0 else { return false }
        let owned = info.st_uid == getuid() || info.st_uid == 0
        return owned && info.st_mode & (S_IWGRP | S_IWOTH) == 0
    }

    /// The file name alone. A full path carries the user's home directory, and
    /// so their account name, into logs.
    fileprivate static func toolName(_ path: String) -> String {
        (path as NSString).lastPathComponent
    }

    /// How a tool run by `runReportingStatus` ended.
    ///
    /// Separate from `run` because some callers need to tell "the tool said no"
    /// apart from "the tool never answered". `security` exits 44 for an item that
    /// does not exist, which is an ordinary answer, while a timeout means it was
    /// waiting on something, and the two call for different responses.
    enum Outcome: Sendable, Equatable {
        /// The tool exited on its own. Standard output is untrimmed. For a tool
        /// killed by a signal nobody here sent, the status is the signal number,
        /// as `Process` reported it.
        case exited(status: Int32, output: Data)
        /// Stopped for running past its timeout.
        case timedOut
        /// Stopped for writing more than it is allowed to.
        case outputTooLarge
        /// The executable could not be started at all.
        case failedToLaunch
    }

    /// - Returns: trimmed standard output, or nil when the tool fails, is killed
    ///   for running too long, or exits non-zero.
    static func run(
        executablePath: String,
        arguments: [String],
        environment: [String: String]? = nil,
        timeout: TimeInterval = 5,
        grace: TimeInterval = Subprocess.terminationGrace
    ) async -> String? {
        let outcome = await runReportingStatus(
            executablePath: executablePath, arguments: arguments, environment: environment,
            timeout: timeout, grace: grace
        )
        guard case .exited(status: 0, let data) = outcome else { return nil }

        let output = String(decoding: data, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return output.isEmpty ? nil : output
    }

    /// Like `run`, but reports the exit status and keeps a timeout distinct
    /// from a failure.
    ///
    /// - Parameter environment: the tool's whole environment, or nil to inherit
    ///   this app's.
    /// - Parameter grace: how long the tool gets between SIGTERM and SIGKILL
    ///   once it has timed out.
    static func runReportingStatus(
        executablePath: String,
        arguments: [String],
        environment: [String: String]? = nil,
        timeout: TimeInterval = 5,
        grace: TimeInterval = Subprocess.terminationGrace
    ) async -> Outcome {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: runSynchronously(
                    executablePath: executablePath,
                    arguments: arguments,
                    environment: environment,
                    timeout: timeout,
                    grace: grace
                ))
            }
        }
    }

    /// Everything here stays on one thread, so the child's descriptors and
    /// state never cross an isolation boundary.
    private static func runSynchronously(
        executablePath: String,
        arguments: [String],
        environment: [String: String]?,
        timeout: TimeInterval,
        grace: TimeInterval
    ) -> Outcome {
        guard let child = Child.spawn(
            executablePath: executablePath, arguments: arguments, environment: environment, withInput: false
        ) else { return .failedToLaunch }
        defer { child.closeDescriptors() }

        let deadline = Deadline(after: timeout)
        var output = Data()
        let end = readOutput(of: child, until: deadline, limit: runOutputLimit) { chunk in
            output.append(contentsOf: chunk)
            return false
        }

        switch end {
        case .endOfFile:
            // The tool closed its output, which normally means it is exiting.
            // It still has to do so before the deadline.
            if child.waitForExit(until: deadline), let status = child.exitStatus {
                return .exited(status: status, output: output)
            }
        case .childExited, .satisfied:
            if let status = child.exitStatus {
                return .exited(status: status, output: output)
            }
        case .timedOut:
            break
        case .tooLarge:
            Log.app.error("\(toolName(executablePath), privacy: .public) wrote more than \(runOutputLimit, privacy: .public) bytes; stopping it")
            child.stop(grace: grace)
            return .outputTooLarge
        }

        Log.app.notice("Timed out waiting for \(toolName(executablePath), privacy: .public)")
        child.stop(grace: grace)
        return .timedOut
    }

    /// Talks to a tool that answers on standard output while its standard input
    /// stays open, such as a JSON-RPC server, collecting lines until
    /// `isComplete` accepts them.
    ///
    /// Input is held open until then because `codex app-server` stops at end of
    /// input, dropping any reply it has not sent yet.
    ///
    /// - Returns: every line read, or nil when the tool fails to start, exits, or
    ///   times out before `isComplete` is satisfied.
    static func exchange(
        executablePath: String,
        arguments: [String],
        input: Data,
        environment: [String: String]? = nil,
        timeout: TimeInterval = 10,
        grace: TimeInterval = Subprocess.terminationGrace,
        isComplete: @escaping @Sendable ([String]) -> Bool
    ) async -> [String]? {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: exchangeSynchronously(
                    executablePath: executablePath,
                    arguments: arguments,
                    input: input,
                    environment: environment,
                    timeout: timeout,
                    grace: grace,
                    isComplete: isComplete
                ))
            }
        }
    }

    private static func exchangeSynchronously(
        executablePath: String,
        arguments: [String],
        input: Data,
        environment: [String: String]?,
        timeout: TimeInterval,
        grace: TimeInterval,
        isComplete: ([String]) -> Bool
    ) -> [String]? {
        guard let child = Child.spawn(
            executablePath: executablePath,
            arguments: arguments,
            environment: environment,
            withInput: true
        ) else { return nil }
        defer { child.closeDescriptors() }

        let deadline = Deadline(after: timeout)
        // A tool that stops reading cannot hold this up either. A tool that died
        // before reading is not an error yet: whatever it did print is still
        // worth reading.
        _ = child.writeInput(input, until: deadline)

        var lines: [String] = []
        var pending = Data()
        let end: ReadEnd
        if isComplete(lines) {
            end = .satisfied
        } else {
            end = readOutput(of: child, until: deadline, limit: exchangeOutputLimit) { chunk in
                // Lines are found by scanning forward, and what was consumed is
                // dropped once per chunk, not once per line. What was pending
                // holds no newline, so only the new chunk is searched: starting
                // over each time made one long line quadratic.
                var start = pending.startIndex
                var unsearched = pending.endIndex
                pending.append(contentsOf: chunk)
                while let newline = pending[unsearched...].firstIndex(of: UInt8(ascii: "\n")) {
                    lines.append(String(decoding: pending[start..<newline], as: UTF8.self))
                    start = newline + 1
                    unsearched = start
                }
                pending.removeSubrange(pending.startIndex..<start)
                return isComplete(lines)
            }
        }

        if end == .timedOut {
            Log.app.notice("Timed out waiting for \(toolName(executablePath), privacy: .public)")
        } else if end == .tooLarge {
            Log.app.error("\(toolName(executablePath), privacy: .public) wrote more than \(exchangeOutputLimit, privacy: .public) bytes; stopping it")
        }
        // A server keeps running after it has answered, so it is stopped here
        // whatever happened, and with it anything it started.
        child.closeInput()
        child.stop(grace: grace)

        return end == .satisfied ? lines : nil
    }

    // MARK: - Reading

    private enum ReadEnd: Equatable {
        /// `consume` accepted what was read.
        case satisfied
        /// Every holder of the pipe closed it.
        case endOfFile
        /// The tool exited, and what it wrote has been read. Something it
        /// started may still hold the pipe, which no longer matters.
        case childExited
        case timedOut
        /// More was written than the caller allows.
        case tooLarge
    }

    /// Reads the child's output until `consume` returns true, the pipe closes,
    /// the child exits, the deadline passes, or more than `limit` bytes have
    /// arrived, whichever comes first.
    ///
    /// Never blocks past the deadline: `poll` is the only wait, and it is given
    /// at most the time left.
    private static func readOutput(
        of child: Child,
        until deadline: Deadline,
        limit: Int,
        consume: (ArraySlice<UInt8>) -> Bool
    ) -> ReadEnd {
        var buffer = [UInt8](repeating: 0, count: 16_384)
        var total = 0

        while true {
            let exited = child.hasExited()

            let remaining = deadline.remainingMilliseconds
            if remaining <= 0 {
                // A tool that finished in the last instant finished; it did not
                // hang. Its output is read in full, but only what is already
                // there.
                guard exited else { return .timedOut }
            }

            // Once the tool has exited, everything it wrote is already in the
            // pipe, so stop as soon as the pipe runs dry. Anything still holding
            // the write end is a descendant, and nothing it sends is the answer.
            let wait = exited ? 0 : min(remaining, pollSliceMilliseconds)
            var descriptor = pollfd(fd: child.output, events: Int16(POLLIN), revents: 0)
            let ready = poll(&descriptor, 1, Int32(wait))
            if ready < 0 {
                if errno == EINTR || errno == EAGAIN { continue }
                return .endOfFile
            }
            if ready == 0 {
                if exited { return .childExited }
                continue
            }

            let count = buffer.withUnsafeMutableBytes { Darwin.read(child.output, $0.baseAddress, $0.count) }
            if count < 0 {
                if errno == EINTR || errno == EAGAIN { continue }
                return .endOfFile
            }
            if count == 0 { return .endOfFile }
            total += count
            if total > limit { return .tooLarge }
            if consume(buffer[0..<count]) { return .satisfied }
            // A descendant writing without pause would otherwise keep this going
            // until the deadline, after the tool itself had finished.
            if exited, remaining <= 0 { return .childExited }
        }
    }
}

// MARK: - Deadline

/// A point on the monotonic clock, so a change to the wall clock cannot stretch
/// or cut short a timeout.
private struct Deadline {
    private let uptimeNanoseconds: UInt64

    init(after interval: TimeInterval) {
        let nanoseconds = UInt64(max(0, interval) * 1_000_000_000)
        uptimeNanoseconds = DispatchTime.now().uptimeNanoseconds + nanoseconds
    }

    var remainingMilliseconds: Int {
        let now = DispatchTime.now().uptimeNanoseconds
        guard now < uptimeNanoseconds else { return 0 }
        // Rounded up, so a wait never ends just short of the deadline and spins.
        return Int((uptimeNanoseconds - now + 999_999) / 1_000_000)
    }

    var hasPassed: Bool { remainingMilliseconds == 0 }
}

// MARK: - Child

/// A tool started in a process group of its own, with pipes for its standard
/// input and output.
///
/// Used from one thread only. Not `Sendable`, and does not need to be.
private final class Child {
    let pid: pid_t
    /// Our end of the tool's standard output, non-blocking.
    let output: Int32
    /// Our end of the tool's standard input, or -1 when it has none or it has
    /// been closed.
    private var input: Int32
    /// Set once the tool has been seen to exit. It is not reaped yet: until it
    /// is, its process ID, and so its process group ID, cannot be reused, which
    /// is what makes signalling the group safe.
    private(set) var exitStatus: Int32?
    /// Whether the zombie has been collected. Only then may the ID be reused.
    private var reaped = false

    private init(pid: pid_t, output: Int32, input: Int32) {
        self.pid = pid
        self.output = output
        self.input = input
    }

    /// - Parameter withInput: whether the tool gets a pipe for standard input.
    ///   Without one it reads `/dev/null`, so a tool that unexpectedly asks for
    ///   input sees end of file rather than waiting for an answer.
    static func spawn(
        executablePath: String,
        arguments: [String],
        environment: [String: String]?,
        withInput: Bool
    ) -> Child? {
        var outputPipe: [Int32] = [-1, -1]
        guard pipe(&outputPipe) == 0 else { return nil }
        var inputPipe: [Int32] = [-1, -1]
        if withInput, pipe(&inputPipe) != 0 {
            closeAll(outputPipe)
            return nil
        }

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        if withInput {
            posix_spawn_file_actions_adddup2(&actions, inputPipe[0], STDIN_FILENO)
        } else {
            posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        }
        posix_spawn_file_actions_adddup2(&actions, outputPipe[1], STDOUT_FILENO)
        posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // SETPGROUP with group 0 makes the tool the leader of a new group.
        // CLOEXEC_DEFAULT keeps every descriptor this app holds out of the tool,
        // including the pipes of any other tool being started at the same time,
        // which would otherwise hold that tool's output open.
        // SETSIGDEF and SETSIGMASK hand the tool default signal handling rather
        // than whatever this process ignores or blocks.
        posix_spawnattr_setflags(&attributes, Int16(
            POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT
                | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK
        ))
        posix_spawnattr_setpgroup(&attributes, 0)
        var defaultSignals = sigset_t()
        sigfillset(&defaultSignals)
        sigdelset(&defaultSignals, SIGKILL)
        sigdelset(&defaultSignals, SIGSTOP)
        posix_spawnattr_setsigdefault(&attributes, &defaultSignals)
        var noSignals = sigset_t()
        sigemptyset(&noSignals)
        posix_spawnattr_setsigmask(&attributes, &noSignals)

        let argv = cStrings([executablePath] + arguments)
        let envp = cStrings(
            (environment ?? ProcessInfo.processInfo.environment).map { "\($0.key)=\($0.value)" }
        )
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }

        var pid: pid_t = 0
        let status = posix_spawn(&pid, executablePath, &actions, &attributes, argv, envp)

        // The tool's ends belong to the tool now, or to nobody if it failed to
        // start. Keeping our copy of the output's write end open would mean the
        // pipe never reaches end of file.
        close(outputPipe[1])
        if withInput { close(inputPipe[0]) }

        guard status == 0 else {
            close(outputPipe[0])
            if withInput { close(inputPipe[1]) }
            return nil
        }

        _ = fcntl(outputPipe[0], F_SETFL, fcntl(outputPipe[0], F_GETFL) | O_NONBLOCK)
        if withInput {
            // A tool that dies before reading would otherwise deliver SIGPIPE,
            // whose default action terminates the app rather than failing the
            // write. Non-blocking so a tool that never reads cannot hold the
            // write past the deadline.
            _ = fcntl(inputPipe[1], F_SETNOSIGPIPE, 1)
            _ = fcntl(inputPipe[1], F_SETFL, fcntl(inputPipe[1], F_GETFL) | O_NONBLOCK)
        }
        return Child(pid: pid, output: outputPipe[0], input: withInput ? inputPipe[1] : -1)
    }

    /// Writes all of `data` to the tool's standard input, unless the tool
    /// closes it or the deadline passes first.
    func writeInput(_ data: Data, until deadline: Deadline) -> Bool {
        guard input >= 0 else { return false }
        var written = 0
        let bytes = [UInt8](data)
        while written < bytes.count {
            let count = bytes.withUnsafeBytes {
                write(input, $0.baseAddress?.advanced(by: written), bytes.count - written)
            }
            if count > 0 {
                written += count
                continue
            }
            if count < 0, errno == EINTR { continue }
            guard count < 0, errno == EAGAIN, !deadline.hasPassed else { return false }
            var descriptor = pollfd(fd: input, events: Int16(POLLOUT), revents: 0)
            _ = poll(&descriptor, 1, Int32(deadline.remainingMilliseconds))
        }
        return true
    }

    func closeInput() {
        guard input >= 0 else { return }
        close(input)
        input = -1
    }

    /// Closes the pipes and reaps the tool if it has exited, so a tool that
    /// finished on its own leaves no zombie.
    func closeDescriptors() {
        closeInput()
        close(output)
        if hasExited() { reap() }
    }

    /// Whether the tool has exited, noticed without reaping it.
    ///
    /// `WNOWAIT` leaves it a zombie, so its process ID, and so its process group
    /// ID, stays reserved until `reap`. That is what makes it safe to signal
    /// the group after the leader is gone.
    func hasExited() -> Bool {
        if exitStatus != nil { return true }
        var info = siginfo_t()
        while true {
            let result = waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT)
            if result < 0, errno == EINTR { continue }
            if result < 0 {
                // Nothing left to wait for, so nothing left to reap either.
                exitStatus = -1
                reaped = true
                return true
            }
            // With WNOHANG, a zero process ID means it is still running.
            guard info.si_pid == pid else { return false }
            exitStatus = info.si_status
            return true
        }
    }

    /// Collects the exited tool, exactly once. Immediate, since it has exited.
    private func reap() {
        guard !reaped, exitStatus != nil else { return }
        reaped = true
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0, errno == EINTR {}
    }

    /// Waits for the tool to exit, but never past `deadline`.
    func waitForExit(until deadline: Deadline) -> Bool {
        while !hasExited() {
            guard !deadline.hasPassed else { return false }
            usleep(10_000)
        }
        return true
    }

    /// Stops the tool and everything in its process group: SIGTERM, then
    /// SIGKILL to the whole group once the tool has exited or `grace` is up.
    ///
    /// The group is killed even when the tool exited by itself or on SIGTERM,
    /// because a member that ignores SIGTERM would otherwise outlive it. That is
    /// safe because the tool is still an unreaped zombie here, so the group ID
    /// is still ours.
    ///
    /// Bounded. If even SIGKILL does not finish the tool within `killWait`, which
    /// only happens to a process stuck in the kernel, it is left to be reaped
    /// in the background rather than waited on here.
    func stop(grace: TimeInterval) {
        if !hasExited() {
            kill(-pid, SIGTERM)
            if !waitForExit(until: Deadline(after: grace) ) {
                Log.app.notice("Killing process group \(self.pid, privacy: .public) after SIGTERM was ignored")
            }
        }
        if !reaped { kill(-pid, SIGKILL) }
        if waitForExit(until: Deadline(after: Subprocess.killWait)) {
            reap()
            return
        }

        Log.app.error("Process \(self.pid, privacy: .public) survived SIGKILL; reaping it in the background")
        reaped = true
        let pid = pid
        DispatchQueue.global(qos: .utility).async {
            var status: Int32 = 0
            while waitpid(pid, &status, 0) < 0, errno == EINTR {}
        }
    }

    /// The exit code for a normal exit, and the signal number for a death by
    /// signal, matching what `Process.terminationStatus` reported.
    private static func decode(_ status: Int32) -> Int32 {
        let signal = status & 0x7f
        return signal == 0 ? (status >> 8) & 0xff : signal
    }

    private static func cStrings(_ strings: [String]) -> [UnsafeMutablePointer<CChar>?] {
        strings.map { strdup($0) } + [nil]
    }

    private static func closeAll(_ descriptors: [Int32]) {
        descriptors.filter { $0 >= 0 }.forEach { close($0) }
    }
}
