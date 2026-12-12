import Foundation

/// The shell scripts behind direct transfers, where the source machine sends a
/// file straight to the destination over its own SSH connection instead of
/// through the phone.
///
/// Everything here is plain POSIX `sh`, run on the machines over SSH. Each
/// script ends with `exit 0` and reports with `key=value` lines on stdout, so
/// a failure still comes back as readable output rather than an exit code.
///
/// The copy is `ssh destination 'cat > partial' < file`, run in the background
/// ignoring hangups so it carries on if the app closes. (Not `nohup`: on macOS
/// it fails over SSH with "can't detach from console".) The destination writes to
/// a hidden partial file and renames it only once every byte has arrived, the
/// same as sending through the phone.
nonisolated enum DirectTransferScripts {
    /// The key the source machine signs in to other machines with, created on
    /// the source the first time the user sets up direct transfers. Its own
    /// file, so the user's other keys are left alone.
    static let keyPath = "$HOME/.ssh/unibrow_transfers_ed25519"
    /// Where a transfer's log, process ID and exit status live on the source.
    static let jobFolder = "$HOME/.cache/unibrow-transfers"

    /// How the source machine reaches the destination.
    struct Destination: Equatable {
        var username: String
        var host: String
        var port: Int
    }

    // MARK: Quoting

    /// Quotes a value for `sh`: `it's` becomes `'it'\''s'`.
    static func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// The command line to run a script through `sh`, whatever the login shell is.
    static func shellCommand(_ script: String) -> String {
        "sh -c " + quote(script)
    }

    // MARK: Signing in from the source

    /// Defines `to`, which runs ssh on the source to the destination: never
    /// asking for a password, accepting a destination it hasn't seen before,
    /// and using the direct-transfer key if it exists (as well as the user's own).
    static func sshFunction(to destination: Destination) -> String {
        let options = [
            "-p", String(destination.port),
            "-o", "BatchMode=yes",
            "-o", "ConnectTimeout=10",
            "-o", "StrictHostKeyChecking=accept-new",
            "-o", "ServerAliveInterval=15",
            "-o", "ServerAliveCountMax=4",
            "-o", "Compression=no",
        ].map(quote).joined(separator: " ")
        let target = quote("\(destination.username)@\(destination.host)")
        return """
        K="\(keyPath)"
        to() { if [ -f "$K" ]; then ssh -i "$K" \(options) \(target) "$@"; else ssh \(options) \(target) "$@"; fi; }
        """
    }

    // MARK: Check

    /// Run on the source before sending: is the file there, and can the source
    /// sign in to the destination? Prints `os=<uname>`, `source=ok|missing`, then
    /// `login=ok|failed|nossh`, with `detail=` lines saying why a login failed.
    /// `destination` is nil when sending to the same machine.
    static func check(sourcePath: String, destination: Destination?) -> String {
        var script = """
        echo "os=$(uname -s)"
        SRC=\(quote(sourcePath))
        if [ -f "$SRC" ] && [ -r "$SRC" ]; then echo source=ok; else echo source=missing; fi

        """
        if let destination {
            script += """
            if ! command -v ssh >/dev/null 2>&1; then echo login=nossh; exit 0; fi
            \(sshFunction(to: destination))
            if out=$(to true 2>&1 </dev/null); then echo login=ok
            else echo login=failed; printf '%s\\n' "$out" | tail -n 3 | sed 's/^/detail=/'; fi

            """
        } else {
            script += "echo login=ok\n"
        }
        return script + "exit 0\n"
    }

    // MARK: Setting up a key

    /// Run on the source: creates the direct-transfer key if needed and prints
    /// `key=<public key>`, or `error=` if it couldn't.
    static func makeKey(comment: String) -> String {
        """
        K="\(keyPath)"
        mkdir -p "$HOME/.ssh" && chmod 700 "$HOME/.ssh" || { echo error=folder; exit 0; }
        if [ ! -f "$K" ]; then
          ssh-keygen -q -t ed25519 -N '' -C \(quote(comment)) -f "$K" </dev/null >/dev/null 2>&1 || { echo error=keygen; exit 0; }
        fi
        echo "key=$(cat "$K.pub")"
        exit 0
        """
    }

    /// Run on the destination: lets the source's key sign in, by adding it to
    /// `~/.ssh/authorized_keys` unless it's already there. Prints
    /// `result=added|already`, or `error=`.
    static func authorize(publicKey: String) -> String {
        let key = quote(publicKey)
        return """
        A="$HOME/.ssh/authorized_keys"
        mkdir -p "$HOME/.ssh" && chmod 700 "$HOME/.ssh" && touch "$A" && chmod 600 "$A" || { echo error=write; exit 0; }
        if grep -qxF \(key) "$A"; then echo result=already
        else
          if [ -s "$A" ] && [ -n "$(tail -c 1 "$A")" ]; then echo >> "$A"; fi
          if printf '%s\\n' \(key) >> "$A"; then echo result=added; else echo error=write; fi
        fi
        if command -v restorecon >/dev/null 2>&1; then restorecon -R "$HOME/.ssh" >/dev/null 2>&1; fi
        exit 0
        """
    }

    /// Whether a line looks like a public key `makeKey` made, before it's
    /// written into another machine's authorized_keys.
    static func isPlausiblePublicKey(_ line: String) -> Bool {
        let parts = line.split(separator: " ", maxSplits: 2)
        guard parts.count >= 2, parts[0] == "ssh-ed25519" else { return false }
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=")
        return parts[1].count > 40
            && parts[1].unicodeScalars.allSatisfy(allowed.contains)
            && !line.contains("\n") && !line.contains("'")
    }

    /// A key comment that says where the key came from, e.g.
    /// "unibrow transfers from Macbook". Kept to plain characters.
    static func keyComment(sourceName: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -_."))
        let name = String(String.UnicodeScalarView(sourceName.unicodeScalars.filter(allowed.contains)))
            .trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? "unibrow transfers" : "unibrow transfers from \(name)"
    }

    // MARK: Transfer

    /// The hidden file the destination writes to until the copy is complete.
    static func partialPath(folder: String, name: String) -> String {
        join(folder, ".\(name).unibrow-partial")
    }

    /// Run on the destination, with the file on stdin: writes it to the
    /// partial file, checks the size, then renames it into place. Anything
    /// short of the whole file is deleted, including when the connection drops.
    static func receive(partialPath: String, finalPath: String, expectedSize: Int64?) -> String {
        let sizeCheck: String
        if let expectedSize {
            sizeCheck = """
            S=$(wc -c < "$P" | tr -d ' ')
            if [ "$S" != "\(expectedSize)" ]; then rm -f "$P"; echo "Only $S of \(expectedSize) bytes arrived." >&2; exit 3; fi

            """
        } else {
            sizeCheck = ""
        }
        return """
        P=\(quote(partialPath)); F=\(quote(finalPath))
        trap 'rm -f "$P"; exit 1' HUP INT TERM PIPE
        cat > "$P" || { rm -f "$P"; exit 1; }
        \(sizeCheck)mv -f "$P" "$F" || { rm -f "$P"; exit 1; }
        """
    }

    /// Run on the source: starts the copy in the background and prints
    /// `started`. The job's files are named after `jobID`, for `poll` and `cancel`.
    static func start(
        jobID: String,
        sourcePath: String,
        destination: Destination?,
        destinationFolder: String,
        name: String,
        expectedSize: Int64?
    ) -> String {
        let partial = partialPath(folder: destinationFolder, name: name)
        let final = join(destinationFolder, name)

        // The copy itself; `$1` is the job's path without an extension.
        let copy: String
        if let destination {
            let remote = shellCommand(receive(partialPath: partial, finalPath: final, expectedSize: expectedSize))
            copy = """
            \(sshFunction(to: destination))
            to \(quote(remote)) < \(quote(sourcePath))
            """
        } else {
            // The same machine: a plain copy, still through a partial file.
            copy = """
            P=\(quote(partial)); F=\(quote(final))
            trap 'rm -f "$P"; exit 1' INT TERM
            cp \(quote(sourcePath)) "$P" && mv -f "$P" "$F" || { rm -f "$P"; false; }
            """
        }
        let job = """
        \(copy)
        echo $? > "$1.exit"
        """

        return """
        D="\(jobFolder)"
        mkdir -p "$D" || { echo error=folder; exit 0; }
        find "$D" -type f -mtime +7 -exec rm -f {} + 2>/dev/null
        J="$D/\(jobID)"
        rm -f "$J.exit"
        ( trap '' HUP; exec sh -c \(quote(job)) sh "$J" ) > "$J.log" 2>&1 < /dev/null &
        echo "$!" > "$J.pid"
        echo started
        exit 0
        """
    }

    /// Run on the source: prints `running`, or `exit=<status>` once done, or
    /// `gone` if the job stopped without finishing. The last log lines follow
    /// as `log=` lines.
    static func poll(jobID: String) -> String {
        """
        J="\(jobFolder)/\(jobID)"
        # Whether it's alive first: a job that ends after this has written its
        # exit status before the check below.
        alive=no
        if [ -f "$J.pid" ] && kill -0 "$(cat "$J.pid")" 2>/dev/null; then alive=yes; fi
        if [ -f "$J.exit" ]; then echo "exit=$(cat "$J.exit")"
        elif [ "$alive" = yes ]; then echo running; exit 0
        else echo gone; fi
        tail -n 4 "$J.log" 2>/dev/null | sed 's/^/log=/'
        exit 0
        """
    }

    /// Run on the source: stops the job and everything it started.
    static func cancel(jobID: String) -> String {
        """
        J="\(jobFolder)/\(jobID)"
        if [ -f "$J.pid" ]; then
          P=$(cat "$J.pid")
          pkill -TERM -P "$P" 2>/dev/null
          kill -TERM "$P" 2>/dev/null
        fi
        echo cancelled
        exit 0
        """
    }

    /// Run on the source once a job is over: removes its files.
    static func cleanUp(jobID: String) -> String {
        """
        J="\(jobFolder)/\(jobID)"
        rm -f "$J.exit" "$J.log" "$J.pid"
        exit 0
        """
    }

    // MARK: Finding a share's folder

    /// Run on the source: prints what the machine knows about where an SMB
    /// share lives on disk, for `sharePath(named:in:)`. Tries macOS's
    /// `sharing`, Samba's `testparm`, and Samba user shares.
    static func findShare(named name: String) -> String {
        let quoted = quote(name)
        return """
        echo "home=$HOME"
        if command -v sharing >/dev/null 2>&1; then sharing -l 2>/dev/null | sed 's/^/sharing=/'; fi
        if command -v testparm >/dev/null 2>&1; then
          p=$(testparm -s --section-name=\(quoted) --parameter-name=path 2>/dev/null)
          [ -n "$p" ] && echo "testparm=$p"
        fi
        if command -v net >/dev/null 2>&1; then net usershare info \(quoted) 2>/dev/null | sed -n 's/^path=/usershare=/p'; fi
        exit 0
        """
    }

    /// Picks the share's folder out of `findShare`'s output, or nil.
    static func sharePath(named name: String, in output: String) -> String? {
        let lines = output.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)

        func values(_ key: String) -> [String] {
            lines.compactMap { line in
                line.hasPrefix(key + "=") ? String(line.dropFirst(key.count + 1)) : nil
            }
        }

        if let path = values("testparm").first(where: { $0.hasPrefix("/") }) { return path }
        if let path = values("usershare").first(where: { $0.hasPrefix("/") }) { return path }

        // `sharing -l` lists blocks of "name: …" and "path: …" separated by
        // blank lines; the SMB name can differ from the top-level one.
        var blockNames: [String] = []
        var blockPath: String?
        for line in values("sharing") + [""] {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                if let blockPath, blockNames.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
                    return blockPath
                }
                blockNames = []
                blockPath = nil
                continue
            }
            if let value = value(of: "name", in: trimmed) { blockNames.append(value) }
            if blockPath == nil, let value = value(of: "path", in: trimmed), value.hasPrefix("/") { blockPath = value }
        }

        // A Mac shares each user's home folder under their name.
        if let home = values("home").first, home.hasPrefix("/"),
           (home as NSString).lastPathComponent.caseInsensitiveCompare(name) == .orderedSame {
            return home
        }
        return nil
    }

    /// "name:		Media" → "Media".
    private static func value(of key: String, in line: String) -> String? {
        let prefix = key + ":"
        guard line.hasPrefix(prefix) else { return nil }
        let value = line.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
        return value.isEmpty ? nil : value
    }

    // MARK: Paths

    /// The file's path on the source machine: the share's folder plus the
    /// path inside the share.
    static func pathOnMachine(shareFolder: String, pathInShare: String) -> String {
        join(shareFolder, pathInShare)
    }

    static func join(_ folder: String, _ name: String) -> String {
        let trimmedName = name.drop { $0 == "/" }
        if trimmedName.isEmpty { return folder }
        var base = folder
        while base.count > 1, base.hasSuffix("/") { base.removeLast() }
        return base == "/" ? "/" + trimmedName : base + "/" + trimmedName
    }

    /// `key=value` lines as a dictionary of arrays.
    static func fields(_ output: String) -> [String: [String]] {
        var result: [String: [String]] = [:]
        for line in output.split(separator: "\n") {
            if let equals = line.firstIndex(of: "=") {
                result[String(line[..<equals]), default: []].append(String(line[line.index(after: equals)...]))
            } else {
                result[String(line), default: []].append("")
            }
        }
        return result
    }
}
