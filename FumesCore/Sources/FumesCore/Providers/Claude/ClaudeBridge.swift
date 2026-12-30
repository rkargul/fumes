import Foundation

/// The command Claude Code runs as its status line.
///
/// A POSIX shell script using only macOS built-ins (`plutil`, `date`, `mv`), so
/// there is nothing to install and nothing to keep running. It is written into
/// Fumes' own folder and referenced from `~/.claude/settings.json` only after
/// the user has seen the change and accepted it.
///
/// Guarantees, each covered by `ClaudeBridgeScriptTests`:
/// - Only four numbers ever reach disk. Each scalar is extracted on its own with
///   `plutil -extract … raw`, checked against a numeric `case` pattern, and the
///   file is assembled with `printf`. Nothing from the input is copied through.
/// - A payload without `rate_limits` leaves the previous reading alone.
/// - Every open session writes here with the figures of its own last reply. An
///   older one never replaces a newer one: a window that has already reset is
///   never stored over one that has not, within one window the higher percentage
///   wins, and a missing window changes nothing. Any other reset time still to
///   come is another account's, or an early reset, and replaces the stored one.
/// - Two sessions storing at once take turns.
/// - It never breaks the user's status line. Its own failures change neither the
///   output nor the exit code. If the user had a status line command before, it
///   is run with the same stdin and its output and exit code pass through
///   unchanged; with none, nothing is printed.
/// - It never runs itself in a loop. The chained command runs with
///   `FUMES_IN_STATUSLINE` set, and a bridge started with it set runs nothing.
///   After 10 seconds a chained command is killed, with everything it started
///   that is still in its process group, including background jobs holding its
///   output open.
public enum ClaudeBridge {
    /// Bumped when the script changes, so a newer app can rewrite an older one.
    public static let version = 4

    public static let script = #"""
    #!/bin/sh
    # Fumes bridge for Claude Code's status line. FUMES-BRIDGE-VERSION 4
    # Stores five_hour/seven_day used_percentage and resets_at, nothing else.
    bridge_dir=${0%/*}
    data_dir=${bridge_dir%/*}
    input=$(cat)

    fumes_number() {
      # Digits with at most one dot, no sign, no exponent, no leading zero.
      case $1 in
        ''|*[!0-9.]*|.*|*.|*.*.*|0[0-9]*) return 1 ;;
      esac
      [ ${#1} -le 24 ]
    }

    fumes_window() {
      used=$(printf '%s' "$input" | /usr/bin/plutil -extract "rate_limits.$1.used_percentage" raw -o - -- - 2>/dev/null) || return 1
      resets=$(printf '%s' "$input" | /usr/bin/plutil -extract "rate_limits.$1.resets_at" raw -o - -- - 2>/dev/null) || return 1
      fumes_number "$used" && fumes_number "$resets" || return 1
      fumes_near "$resets" || return 1
      printf '{"used_percentage":%s,"resets_at":%s}' "$used" "$resets"
    }

    # No window is longer than a week, so a reset time past 8 days is wrong, and
    # once stored it would beat every real one.
    fumes_near() { [ "${1%%.*}" -le $((now + 691200)) ]; }

    fumes_stored() {
      old_used=$(/usr/bin/plutil -extract "$1.used_percentage" raw -o - -- "$file" 2>/dev/null) || return 1
      old_resets=$(/usr/bin/plutil -extract "$1.resets_at" raw -o - -- "$file" 2>/dev/null) || return 1
      fumes_number "$old_used" && fumes_number "$old_resets" && fumes_near "$old_resets"
    }

    # Whether the window in $used and $resets may replace the stored one. Reset
    # times less than a minute apart are the same window. The same percentage is
    # not newer: Claude Code repeats its last figures when it only redraws.
    fumes_newer() {
      /usr/bin/awk 'BEGIN {
        used = ARGV[1] + 0; resets = ARGV[2] + 0; old_used = ARGV[3] + 0; old_resets = ARGV[4] + 0; now = ARGV[5] + 0
        if (old_resets <= now) exit 0
        if (resets > old_resets - 60 && resets < old_resets + 60) exit !(used > old_used)
        exit !(resets > now)
      }' "$used" "$resets" "$old_used" "$old_resets" "$now"
    }

    # Prints the window to store and succeeds when it is this session's. Otherwise
    # prints the stored one, or null, and fails.
    fumes_merge() {
      if new=$(fumes_window "$1"); then
        used=${new#*:}; used=${used%%,*}
        resets=${new##*:}; resets=${resets%\}}
        if ! fumes_stored "$1" || fumes_newer; then printf '%s' "$new"; return 0; fi
      fi
      fumes_stored "$1" && printf '{"used_percentage":%s,"resets_at":%s}' "$old_used" "$old_resets" || printf null
      return 1
    }

    fumes_store() {
      umask 077
      # One at a time, or the slower of two could undo the other. Skipped when it
      # stays busy: this session's next redraw stores again. An older macOS cannot
      # lock like this (another exit code) and stores without.
      exec 9<"$0"
      /usr/bin/lockf -s -t 1 9
      [ $? -ne 75 ] || return 0
      file="$data_dir/claude-limits.json"
      now=$(/bin/date +%s) || return 0
      changed=
      five=$(fumes_merge five_hour) && changed=1
      seven=$(fumes_merge seven_day) && changed=1
      # Nothing usable, or only older figures: leave the previous reading alone.
      [ -n "$changed" ] || return 0
      tmp="$data_dir/.claude-limits.$$.tmp"
      if printf '{"received_at":%s,"five_hour":%s,"seven_day":%s}\n' "$now" "$five" "$seven" > "$tmp"; then
        /bin/mv -f "$tmp" "$file" || /bin/rm -f "$tmp"
      else
        /bin/rm -f "$tmp"
      fi
    }

    ( fumes_store ) >/dev/null 2>&1

    # Set for the chained command below. Finding it set means that command led
    # back here, so running it again would never end.
    [ -z "${FUMES_IN_STATUSLINE:-}" ] || exit 0

    original="$bridge_dir/original-command"
    if [ -s "$original" ]; then
      command=$(cat "$original")
      FUMES_IN_STATUSLINE=1
      export FUMES_IN_STATUSLINE
      # macOS has no timeout(1). The command gets its own process group so that
      # everything it started can be stopped with it.
      if [ -x /usr/bin/perl ]; then
        printf '%s' "$input" | /usr/bin/perl -e '
          use IO::Select;
          my ($limit, $command) = @ARGV;
          pipe(my $out, my $out_w); pipe(my $err, my $err_w);
          my $pid = fork;
          exec "/bin/sh", "-c", $command unless defined $pid;
          if (!$pid) {
            setpgrp(0, 0);
            open STDOUT, ">&", $out_w; open STDERR, ">&", $err_w;
            exec "/bin/sh", "-c", $command;
            exit 127;
          }
          setpgrp($pid, $pid);
          close $out_w; close $err_w;
          sub code { $? & 127 ? 128 + ($? & 127) : $? >> 8 }
          my $stop = sub {
            # The command may be done while something it left behind is not.
            my $done = waitpid($pid, 1) == $pid;
            my $code = code();
            kill "TERM", -$pid;
            select(undef, undef, undef, 0.2);
            kill "KILL", -$pid;
            exit($_[0] ne "ALRM" ? 143 : $done ? $code : 124);
          };
          $SIG{$_} = $stop for qw(ALRM TERM INT HUP PIPE);
          alarm $limit;
          # Output is relayed, so the limit lasts until nothing holds it open.
          my %to = (fileno($out) => \*STDOUT, fileno($err) => \*STDERR);
          my $open = IO::Select->new($out, $err);
          while ($open->count) {
            for my $from ($open->can_read) {
              my $read = sysread($from, my $data, 65536);
              if (!$read) { $open->remove($from); next }
              my $sent = 0;
              while ($sent < $read) {
                $sent += syswrite($to{fileno $from}, $data, $read - $sent, $sent) || last;
              }
            }
          }
          waitpid $pid, 0;
          exit code();
        ' "${FUMES_STATUSLINE_TIMEOUT:-10}" "$command"
      else
        printf '%s' "$input" | /bin/sh -c "$command"
      fi
      exit $?
    fi
    exit 0
    """#

    /// Single-quotes a path so a shell reads it back as one word, whatever it
    /// contains. Application Support has a space in it.
    public static func shellQuoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Exactly what is written to settings.json as the status line command.
    public static func command(for paths: ClaudeBridgePaths) -> String {
        shellQuoted(paths.scriptURL.path)
    }

    /// Forms of our command that still count as ours: the quoted one we write,
    /// the bare path, and anything else that simply runs the script, however the
    /// path is spelled (symlink, `~`, another shell). Compound commands are not
    /// ours, since they do more than run it; the script's own guard covers them.
    public static func recognizes(_ command: String, paths: ClaudeBridgePaths) -> Bool {
        let path = paths.scriptURL.path
        let accepted: Set<String> = [
            shellQuoted(path), path, "/bin/sh \(shellQuoted(path))", "sh \(shellQuoted(path))"
        ]
        return accepted.contains(command.trimmingCharacters(in: .whitespaces))
            || runsFile(command, at: paths.scriptURL)
    }

    /// True when a command calls the bridge somewhere along the way: it names
    /// it, or runs a small script that does. Paths built up from variables are
    /// not followed.
    static func leadsBack(_ command: String, paths: ClaudeBridgePaths) -> Bool {
        let tail = "\(paths.directory.lastPathComponent)/bridge/\(paths.scriptURL.lastPathComponent)"
        func names(_ text: String) -> Bool { text.replacingOccurrences(of: "\\", with: "").contains(tail) }
        if names(command) { return true }
        return (shellWords(command, splitting: true) ?? []).contains { word in
            guard word.contains("/") else { return false }
            let url = URL(fileURLWithPath: word).resolvingSymlinksInPath()
            if isSameFile(url, paths.scriptURL) { return true }
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  attributes[.type] as? FileAttributeType == .typeRegular,
                  (attributes[.size] as? NSNumber)?.intValue ?? .max <= 65_536,
                  let text = try? String(contentsOf: url, encoding: .utf8) else { return false }
            return names(text)
        }
    }

    private static let launchers: Set<String> = [
        "sh", "bash", "zsh", "dash", "ksh", "exec", "env", "command", "nohup", "source", "."
    ]

    /// True when the program a simple command runs is the file at `url`.
    private static func runsFile(_ command: String, at url: URL) -> Bool {
        guard var words = shellWords(command) else { return false }
        while let word = words.first {
            words.removeFirst()
            if launchers.contains((word as NSString).lastPathComponent) { continue }
            if word.hasPrefix("-") {
                // `sh -c '…'`: what runs is inside the next word.
                if word.hasSuffix("c"), let inner = words.first { return runsFile(inner, at: url) }
                continue
            }
            if word.range(of: "^[A-Za-z_][A-Za-z0-9_]*=", options: .regularExpression) != nil { continue }
            return word.contains("/") && isSameFile(URL(fileURLWithPath: word), url)
        }
        return false
    }

    private static func isSameFile(_ first: URL, _ second: URL) -> Bool {
        let a = first.resolvingSymlinksInPath(), b = second.resolvingSymlinksInPath()
        // Device and inode also catch hard links and a different letter case.
        func identity(_ url: URL) -> [NSNumber]? {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let device = attributes[.systemNumber] as? NSNumber,
                  let inode = attributes[.systemFileNumber] as? NSNumber else { return nil }
            return [device, inode]
        }
        if let one = identity(a), let two = identity(b) { return one == two }
        return a.standardizedFileURL.path == b.standardizedFileURL.path
    }

    /// The words of a simple command, with quotes, escapes, `~` and `$HOME`
    /// resolved. Nil for unbalanced quotes and, unless `splitting` them into
    /// words too, for pipelines, lists and subshells.
    private static func shellWords(_ command: String, splitting: Bool = false) -> [String]? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let text = command
            .replacingOccurrences(of: "${HOME}", with: "$HOME")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var words: [String] = []
        var word = ""
        var started = false
        var quote: Character?
        var index = text.startIndex
        var previous: Character = " "

        func finish() {
            if started { words.append(word) }
            word = ""
            started = false
        }

        while index < text.endIndex {
            let character = text[index]
            let rest = text[index...]
            index = text.index(after: index)
            defer { previous = character }

            if quote != "'", rest.hasPrefix("$HOME") {
                word += home
                started = true
                index = text.index(index, offsetBy: 4)
            } else if let open = quote {
                if character == open {
                    quote = nil
                } else if open == "\"", character == "\\", index < text.endIndex, "\"\\$`".contains(text[index]) {
                    word.append(text[index])
                    index = text.index(after: index)
                } else {
                    word.append(character)
                }
            } else {
                switch character {
                case "'", "\"":
                    quote = character
                    started = true
                case "\\":
                    guard index < text.endIndex else { return nil }
                    word.append(text[index])
                    started = true
                    index = text.index(after: index)
                case " ", "\t", "<", ">":
                    finish()
                case "&" where previous == ">":
                    finish()
                case ";", "|", "&", "(", ")", "`", "\n":
                    guard splitting else { return nil }
                    finish()
                case "~" where !started && (index == text.endIndex || text[index] == "/"):
                    word = home
                    started = true
                default:
                    word.append(character)
                    started = true
                }
            }
        }
        guard quote == nil else { return nil }
        finish()
        return words
    }

    /// Writes the script, the user's original command (or removes the file when
    /// there was none) and a record of what was replaced. Owner only. Whatever
    /// is about to be overwritten or removed is backed up first.
    /// `keepingOriginal` leaves the saved command exactly as it is.
    static func install(
        paths: ClaudeBridgePaths,
        originalCommand: String?,
        record: Data?,
        keepingOriginal: Bool = false,
        fileManager: FileManager = .default
    ) throws {
        try fileManager.createDirectory(
            at: paths.bridgeDirectory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        // The parent too, which may have been created by something else.
        try? fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: paths.directory.path)
        try write(Data(script.utf8), to: paths.scriptURL, mode: 0o700, fileManager: fileManager)
        if !keepingOriginal {
            let data = originalCommand.map { Data($0.utf8) }
            try backUp(paths.originalCommandURL, replacedBy: data, paths: paths, fileManager: fileManager)
            if let data {
                try write(data, to: paths.originalCommandURL, mode: 0o600, fileManager: fileManager)
            } else {
                try? fileManager.removeItem(at: paths.originalCommandURL)
            }
        }
        if let record {
            try backUp(paths.recordURL, replacedBy: record, paths: paths, fileManager: fileManager)
            // Atomic: written to a temporary file, then renamed into place.
            try write(record, to: paths.recordURL, mode: 0o600, fileManager: fileManager)
        }
    }

    static let keptBridgeBackups = 5

    /// Copies a bridge file outside the bridge folder, which disconnecting
    /// deletes, unless it is absent, empty or not about to change.
    static func backUp(
        _ url: URL, replacedBy new: Data?, paths: ClaudeBridgePaths, fileManager: FileManager = .default
    ) throws {
        guard fileManager.fileExists(atPath: url.path) else { return }
        let old = try Data(contentsOf: url)
        guard !old.isEmpty, old != new else { return }
        let directory = paths.backupDirectory
        try fileManager.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        let prefix = url.lastPathComponent + "."
        func existing() -> [String] {
            ((try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? [])
                .filter { $0.hasPrefix(prefix) }.sorted()
        }
        if let newest = existing().last,
           (try? Data(contentsOf: directory.appendingPathComponent(newest))) == old { return }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let name = prefix + formatter.string(from: Date())
        try write(old, to: directory.appendingPathComponent(name), mode: 0o600, fileManager: fileManager)
        for stale in existing().dropLast(keptBridgeBackups) {
            try? fileManager.removeItem(at: directory.appendingPathComponent(stale))
        }
    }

    static func write(_ data: Data, to url: URL, mode: Int16, fileManager: FileManager) throws {
        try data.write(to: url, options: .atomic)
        try fileManager.setAttributes([.posixPermissions: NSNumber(value: mode)], ofItemAtPath: url.path)
    }

    /// True when the installed script is the one this build ships.
    static func isCurrent(paths: ClaudeBridgePaths) -> Bool {
        (try? Data(contentsOf: paths.scriptURL)) == Data(script.utf8)
    }
}
