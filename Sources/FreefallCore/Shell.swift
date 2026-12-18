import Foundation

/// Decides whether a shell command needs the user's OK even with Full Access on:
/// anything that looks risky, or that downloads or installs something big.
public enum CommandRisk {
    private static let rules: [(pattern: String, reason: String)] = [
        (#"\bsudo\b|\bsu\s"#, "runs as administrator"),
        (#"(^|[\s;&|(/`"'])(rm|unlink|shred|srm)\s|\bfind\b.*\s-delete\b"#, "deletes files permanently (trash_file is undoable)"),
        (#"\b(dd|mkfs|newfs|fdisk|diskutil|gpt)\b"#, "works on disks directly"),
        (#"\b(chmod|chown)\b[^;&|]*\s-[a-zA-Z]*R|\bchmod\s+[0-7]*777\b"#, "changes permissions on many files"),
        (#"\b(curl|wget)\b[^;&]*\|\s*(sudo\s+)?(sh|bash|zsh|python3?|ruby|perl|node)\b"#, "runs a script straight from the internet"),
        (#"base64\s+(-d|-D|--decode)[^;&]*\|\s*(sh|bash|zsh)"#, "runs hidden encoded commands"),
        (#"\bwget\b|\bcurl\b[^;&|]*(\s-[a-zA-Z]*[oO]\b|--output|--remote-name)"#, "downloads a file"),
        (#"\b(brew|npm|pnpm|yarn|bun|pip3?|pipx|uv|gem|cargo|port|mas|go)\s+(install|add|i|get|upgrade|update|reinstall)\b"#, "installs software, which can be a big download"),
        (#"\b(softwareupdate|xcode-select\s+--install|installer)\b"#, "installs system software"),
        (#"\bgit\s+clone\b|\b(docker|podman)\s+(pull|run)\b|\bollama\s+(pull|run)\b|\bhuggingface-cli\s+download\b|\bhf\s+download\b"#, "downloads something that can be big"),
        (#"\bdefaults\s+(write|delete)\b|\blaunchctl\b|\b(csrutil|spctl|tccutil|nvram|pmset|systemsetup|networksetup|scutil|profiles|dscl)\b"#, "changes system settings"),
        (#"\b(killall|pkill|shutdown|reboot|halt)\b|\bkill\s+-9\b"#, "stops programs or the Mac"),
        (#"\bcrontab\b|LaunchAgents|LaunchDaemons|\blogin\s+items\b"#, "sets something to run automatically"),
        (#"\bsecurity\s+(delete|add|dump|find-\w+-password)|\.ssh/|\.aws/|\.gnupg|Keychains|id_(rsa|ed25519)"#, "touches passwords, keys or credentials"),
        (#"\bgit\s+(push\b[^;&|]*(--force|\s-f\b)|reset\s+--hard|clean\s+-[a-zA-Z]*f)"#, "rewrites or throws away git history"),
        (#">\s*/(etc|System|Library|usr|bin|sbin|private)/|\b(mv|cp)\b[^;&|]*\s/(System|Library|usr|bin|sbin|etc)/"#, "writes into system folders"),
        (#"do\s+shell\s+script|System\s+Events|with\s+hidden\s+answer"#, "controls other apps or asks for a password"),
        (#"\b(python3?|perl|ruby|node|osascript|sh|bash|zsh)\s+(-\S+\s+)*-[a-zA-Z]*[ce]\b[^;&|]*(http|socket|urllib|subprocess|os\.system|unlink|rmtree)|\beval\s"#, "runs code written inside the command"),
        (#"(^|[\s/='"])\.(env|netrc|npmrc|pypirc|git-credentials)\b|\.(pem|p12|pfx|kdbx)\b|mcp\.json|chat\.db|Library/(Messages|Mail|Cookies|Safari)|Login\s*Data|\.config/(gh|gcloud)|\.kube"#, "touches passwords, keys or private messages"),
        (#"\.(zshrc|zshenv|zprofile|zlogin|bashrc|bash_profile|profile)\b|API/AddIns"#, "can change what runs by itself"),
        (#"\b(curl|wget|nc|ncat|ssh|sftp|ftp|telnet)\b[^;]*(\$\(|`|<\(|@)"#, "may send data off this Mac"),
        (#"administrator\s+privileges"#, "asks for administrator rights"),
        (#"\b(nc|ncat|socat)\b[^;&|]*\s-[a-zA-Z]*l"#, "opens a network listener"),
        (#"\bscp\b|\brsync\b[^;&|]*:[^\s]|\bcurl\b[^;&|]*\s(-d|--data|-F|--form|-T|--upload-file)\b"#, "sends data off this Mac"),
    ]

    /// Why the command needs a yes, or nil if it can just run.
    public static func assess(_ command: String) -> String? {
        let reasons = rules.compactMap { r in
            command.range(of: r.pattern, options: [.regularExpression, .caseInsensitive]) != nil ? r.reason : nil
        }
        return reasons.isEmpty ? nil : Array(NSOrderedSet(array: reasons)).compactMap { $0 as? String }.joined(separator: "; ")
    }
}

/// Runs a shell command the way Terminal would, with no input and a time limit.
public enum Shell {
    static let maxOutput = 20_000

    public static func run(_ command: String, in dir: String? = nil, timeout: Double = 120) async -> String {
        await withCheckedContinuation { c in
            DispatchQueue.global().async { c.resume(returning: runSync(command, in: dir, timeout: timeout)) }
        }
    }

    static func runSync(_ command: String, in dir: String?, timeout: Double) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-l", "-c", command]   // a login shell, so Homebrew and the user's PATH work
        p.currentDirectoryURL = FileTools.url(dir ?? "~")
        p.standardInput = FileHandle.nullDevice
        let out = Pipe()
        p.standardOutput = out; p.standardError = out
        let lock = NSLock()
        var data = Data()
        out.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            lock.withLock { if data.count < maxOutput * 2 { data.append(d) } }
        }
        do { try p.run() } catch { return "Failed to start: \(error.localizedDescription)" }
        let deadline = Date().addingTimeInterval(min(max(timeout, 1), 600))
        var timedOut = false
        while p.isRunning {
            if Date() > deadline { timedOut = true; p.terminate(); Thread.sleep(forTimeInterval: 0.5); if p.isRunning { kill(p.processIdentifier, SIGKILL) }; break }
            Thread.sleep(forTimeInterval: 0.05)
        }
        p.waitUntilExit()
        out.fileHandleForReading.readabilityHandler = nil
        let rest = out.fileHandleForReading.readDataToEndOfFile()
        var text = lock.withLock { String(decoding: data + rest, as: UTF8.self) }
        if text.count > maxOutput { text = String(text.prefix(maxOutput / 2)) + "\n…[output cut]…\n" + String(text.suffix(maxOutput / 2)) }
        let status = timedOut ? "stopped after \(Int(timeout)) s" : "exit code \(p.terminationStatus)"
        return text.isEmpty ? "(no output, \(status))" : text + "\n(\(status))"
    }
}
