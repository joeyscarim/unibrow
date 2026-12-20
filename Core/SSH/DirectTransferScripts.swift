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
        /// The address to use. `check` tries each of `hosts` and reports the
        /// one that worked, which goes here for the copy itself.
        var host: String
        var port: Int
        /// Every address, in the order to try, for a machine with several.
        var hosts: [String] = []

        /// The addresses `check` tries, in order.
        var candidateHosts: [String] {
            hosts.count > 1 ? hosts : [host]
        }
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

    /// `sh` code that prints the total size in bytes of the files under the
    /// path in `variable`. Sizes come from the file system, so it's
    /// quick even for big files. Symbolic links aren't followed or counted.
    static func byteCount(of variable: String) -> String {
        #"find "$\#(variable)" -type f -exec wc -c {} + 2>/dev/null | awk '$2 != "total" { s += $1 } END { printf "%.0f\n", s }'"#
    }

    /// Run on the source before sending: is the file (or folder) there, and
    /// can the source sign in to the destination? Prints `os=<uname>`,
    /// `source=ok|missing`, then `login=ok|failed|nossh`, with `detail=` lines
    /// saying why a login failed, and `host=` for the address that worked when
    /// the destination has several. Also `bytes=`: a file's size, or the total
    /// size of a folder's files. For a folder, `tar=missing` if it can't be
    /// packed up; `real=` with the folder's own path when `sourcePath` is a
    /// link to it, which is the path to give `start`; and on the same machine,
    /// `inside=yes` if `destinationFolder` is the folder or inside it.
    /// `destination` is nil when sending to the same machine.
    ///
    /// Adding up a big folder takes a while. With `measuring` off there's no
    /// `bytes=`: for asking only whether the copy could go ahead.
    static func check(
        sourcePath: String,
        destination: Destination?,
        isFolder: Bool = false,
        destinationFolder: String? = nil,
        measuring: Bool = true
    ) -> String {
        var script = """
        echo "os=$(uname -s)"
        SRC=\(quote(sourcePath))

        """
        if isFolder {
            let size = measuring ? "; echo \"bytes=$(\(byteCount(of: "SRC")))\"" : ""
            // Packing up a link would send the link, not the folder it points at.
            script += """
            if [ -L "$SRC" ] && [ -d "$SRC" ]; then R=$(cd "$SRC" 2>/dev/null && pwd -P); if [ -n "$R" ]; then SRC=$R; printf 'real=%s\\n' "$R"; fi; fi
            if [ -d "$SRC" ] && [ -r "$SRC" ] && [ -x "$SRC" ]; then echo source=ok\(size)
            else echo source=missing; fi
            command -v tar >/dev/null 2>&1 || echo tar=missing

            """
            if destination == nil, let destinationFolder {
                // Real paths, so links like /home → /var/home don't hide it.
                script += """
                A=$(cd "$SRC" 2>/dev/null && pwd -P); B=$(cd \(quote(destinationFolder)) 2>/dev/null && pwd -P)
                if [ -n "$A" ] && [ -n "$B" ]; then case "$B/" in "$A"/*) echo inside=yes;; esac; fi

                """
            }
        } else {
            script += """
            if [ -f "$SRC" ] && [ -r "$SRC" ]; then echo source=ok; echo "bytes=$(wc -c < "$SRC" | tr -d ' ')"
            else echo source=missing; fi

            """
        }
        if let destination, destination.candidateHosts.count > 1 {
            // Each address in turn, until one signs in: say the home address,
            // then Tailscale. Prints `host=` for the one that did, and the
            // last line of what went wrong at each that didn't.
            script += """
            if ! command -v ssh >/dev/null 2>&1; then echo login=nossh; exit 0; fi

            """
            for host in destination.candidateHosts {
                var attempt = destination
                attempt.host = host
                script += """
                \(sshFunction(to: attempt))
                H=\(quote(host))
                if out=$(to true 2>&1 </dev/null); then echo "host=$H"; echo login=ok; exit 0; fi
                printf 'detail=%s: %s\\n' "$H" "$(printf '%s\\n' "$out" | tail -n 1)"

                """
            }
            script += "echo login=failed\n"
        } else if let destination {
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
    ///
    /// A file already at `finalPath` is replaced only if `replace`, and a
    /// folder there never is: `mv` would put the file inside it. `modified`
    /// is the date to give the file, which would otherwise be dated now.
    static func receive(
        partialPath: String,
        finalPath: String,
        expectedSize: Int64?,
        replace: Bool = true,
        modified: Date? = nil
    ) -> String {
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
        \(sizeCheck)\(inTheWay(replace: replace, otherwise: "exit 4"))
        \(stamp(modified))mv -f "$P" "$F" || { rm -f "$P"; exit 1; }
        """
    }

    /// `sh` code that stops a file at `$P` taking the place of what's at
    /// `$F` when it shouldn't: deletes `$P`, says why, and runs `otherwise`.
    private static func inTheWay(replace: Bool, otherwise: String) -> String {
        let folder = #"if [ -d "$F" ]; then rm -f "$P"; echo "A folder with that name is already there." >&2; \#(otherwise); fi"#
        guard !replace else { return folder }
        return folder + "\n" + #"if [ -e "$F" ] || [ -L "$F" ]; then rm -f "$P"; echo "Something with that name is already there." >&2; \#(otherwise); fi"#
    }

    /// `sh` code that dates the file at `$P`, or nothing for a date `touch`
    /// has no way to write. The date is given in UTC, so the machine's own
    /// time zone doesn't come into it.
    private static func stamp(_ modified: Date?) -> String {
        guard let modified else { return "" }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: modified)
        guard let year = parts.year, (1970...9999).contains(year),
              let month = parts.month, let day = parts.day,
              let hour = parts.hour, let minute = parts.minute, let second = parts.second else { return "" }
        let time = String(format: "%04d%02d%02d%02d%02d.%02d", year, month, day, hour, minute, second)
        return "TZ=UTC0 touch -t \(time) \"$P\" 2>/dev/null\n"
    }

    /// Run on the destination, with a `tar` stream of the folder on stdin:
    /// unpacks it into a hidden partial folder, checks the total size, then
    /// moves it into place (removing what's there first if `replace`).
    /// Anything short of the whole folder is deleted.
    static func receiveFolder(
        partialPath: String,
        sourceName: String,
        finalPath: String,
        expectedBytes: Int64,
        replace: Bool
    ) -> String {
        let unpacked = join(partialPath, sourceName)
        // `mv` onto an existing folder would put the copy inside it, so a name
        // that's taken is either cleared (Replace) or stops the copy.
        let existing = replace
            ? #"if [ -e "$F" ] || [ -L "$F" ]; then rm -rf "$F" || { rm -rf "$P"; exit 1; }; fi"# + "\n"
            : #"if [ -e "$F" ] || [ -L "$F" ]; then rm -rf "$P"; echo "Something with that name is already there." >&2; exit 4; fi"# + "\n"
        return """
        P=\(quote(partialPath)); F=\(quote(finalPath)); U=\(quote(unpacked))
        trap 'rm -rf "$P"; exit 1' HUP INT TERM PIPE
        rm -rf "$P"; mkdir -p "$P" || exit 1
        X=""; if tar --version 2>/dev/null | grep -q GNU; then X="--warning=no-unknown-keyword"; fi
        tar $X -xf - -C "$P" || { rm -rf "$P"; exit 1; }
        S=$(\(byteCount(of: "U")))
        if [ "$S" != "\(expectedBytes)" ]; then rm -rf "$P"; echo "Only $S of \(expectedBytes) bytes arrived." >&2; exit 3; fi
        \(existing)mv "$U" "$F" && rmdir "$P" || { rm -rf "$P"; exit 1; }
        """
    }

    /// Run on the destination: how much of a folder copy has arrived, as `bytes=`.
    static func partialFolderSize(partialPath: String) -> String {
        """
        P=\(quote(partialPath))
        if [ -d "$P" ]; then echo "bytes=$(\(byteCount(of: "P")))"; fi
        exit 0
        """
    }

    /// Run on the destination: how much of a copy has arrived, as `bytes=`,
    /// whether it's a file or a folder.
    static func partialSize(partialPath: String) -> String {
        """
        P=\(quote(partialPath))
        if [ -e "$P" ]; then echo "bytes=$(\(byteCount(of: "P")))"; fi
        exit 0
        """
    }

    /// Run on the destination after cancelling a copy: removes the partial
    /// folder (or file) if it's still there.
    static func removePartialFolder(partialPath: String) -> String {
        """
        rm -rf \(quote(partialPath))
        exit 0
        """
    }

    /// Whether a name is safe to build a destination path from: one path
    /// component, not "." or "..". (Folders get replaced with `rm -rf`.)
    static func isSafeName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0")
    }

    /// Run on the source: starts the copy in the background and prints
    /// `started`. The job's files are named after `jobID`, for `poll` and
    /// `cancel`. A folder is sent as a `tar` stream; `expectedSize` is then the
    /// total size of its files, from `check`.
    ///
    /// Something already there with that name stops the copy unless
    /// `replace`. Replacing a folder deletes the one that's there, once the
    /// new one has all arrived. `modified` is the date to give a file sent
    /// to another machine, which would otherwise be dated when it arrived.
    static func start(
        jobID: String,
        sourcePath: String,
        destination: Destination?,
        destinationFolder: String,
        name: String,
        expectedSize: Int64?,
        isFolder: Bool = false,
        replace: Bool = false,
        modified: Date? = nil
    ) -> String {
        let partial = partialPath(folder: destinationFolder, name: name)
        let final = join(destinationFolder, name)

        // The copy itself; `$1` is the job's path without an extension.
        let copy: String
        if isFolder {
            let parent = (sourcePath as NSString).deletingLastPathComponent
            let sourceName = (sourcePath as NSString).lastPathComponent
            let receive = shellCommand(receiveFolder(
                partialPath: partial,
                sourceName: sourceName,
                finalPath: final,
                expectedBytes: expectedSize ?? 0,
                replace: replace
            ))
            // COPYFILE_DISABLE stops macOS adding "._" files for extended attributes.
            let pack = "cd \(quote(parent.isEmpty ? "/" : parent)) && COPYFILE_DISABLE=1 tar -cf - \(quote(sourceName))"
            if let destination {
                copy = """
                \(sshFunction(to: destination))
                ( \(pack) ) | to \(quote(receive))
                """
            } else {
                copy = "( \(pack) ) | \(receive)"
            }
        } else if let destination {
            let remote = shellCommand(receive(
                partialPath: partial,
                finalPath: final,
                expectedSize: expectedSize,
                replace: replace,
                modified: modified
            ))
            copy = """
            \(sshFunction(to: destination))
            to \(quote(remote)) < \(quote(sourcePath))
            """
        } else {
            // The same machine: a plain copy, still through a partial file,
            // dated like the original. Nothing here may `exit`, or the
            // job's exit status below would never be written.
            copy = """
            S=\(quote(sourcePath)); P=\(quote(partial)); F=\(quote(final))
            trap 'rm -f "$P"; exit 1' INT TERM
            copy() {
            cp "$S" "$P" || return 1
            \(inTheWay(replace: replace, otherwise: "return 4"))
            touch -r "$S" "$P" 2>/dev/null
            mv -f "$P" "$F"
            }
            copy; R=$?; if [ "$R" != 0 ]; then rm -f "$P"; fi; ( exit "$R" )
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

    /// Run on the source: stops the job and everything it started, deepest
    /// first. (A pipeline runs each side in a subshell, so `tar` and `ssh` can
    /// be grandchildren of the job.)
    static func cancel(jobID: String) -> String {
        """
        J="\(jobFolder)/\(jobID)"
        stop() { for c in $(pgrep -P "$1" 2>/dev/null); do stop "$c"; done; kill -TERM "$1" 2>/dev/null; }
        if [ -f "$J.pid" ]; then stop "$(cat "$J.pid")"; fi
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

    /// Run on a machine: is `folder` a folder there that can be added to,
    /// and are `names` in it? Prints `folder=ok|readonly|closed|missing`,
    /// then (unless it's closed or missing) `found=<how many of the names
    /// are there>`.
    ///
    /// For telling whether a share's folder on the machine really is where
    /// the share is: what a folder shows over SMB should be in it.
    ///
    /// `closed` is a folder that's there but can't be looked into, which
    /// isn't the same as the wrong folder. It's found by listing it, since
    /// a Mac that keeps SSH out of a folder still says it's readable.
    static func lookFor(_ names: [String], in folder: String) -> String {
        var script = """
        D=\(quote(folder))
        if [ ! -d "$D" ]; then echo folder=missing; exit 0; fi
        if ! ls "$D" >/dev/null 2>&1; then echo folder=closed; exit 0; fi
        if [ -w "$D" ] && [ -x "$D" ]; then echo folder=ok; else echo folder=readonly; fi
        n=0

        """
        for name in names where isSafeName(name) {
            script += #"if [ -e "$D"/\#(quote(name)) ] || [ -L "$D"/\#(quote(name)) ]; then n=$((n + 1)); fi"# + "\n"
        }
        return script + "echo \"found=$n\"\nexit 0\n"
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
