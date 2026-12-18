import Foundation

/// How much Freefall may do without asking, from most to least.
/// What turning on Full Access gives up, shown before it is turned on.
public let fullAccessWarning = "Freefall will never check with you first: not before sending, buying, deleting, running commands, opening files that hold passwords and keys, starting a 3D print or changing its own code. If it misunderstands you, or a web page tricks it, some of that can't be undone."

public enum SecurityLevel: String, CaseIterable, Identifiable, Sendable {
    case full, balanced, ask, locked
    public var id: String { rawValue }
    public var name: String {
        switch self {
        case .full: "Full Access"
        case .balanced: "Balanced"
        case .ask: "Ask Every Time"
        case .locked: "Super Secure"
        }
    }
    public var summary: String {
        switch self {
        case .full: "Never asks. It sends, buys, deletes, runs any command, opens private files and keys, starts 3D prints and changes its own code on its own. The only stop left is OpenAI's: if it flags something on screen as a trick, you're asked."
        case .balanced: "Looks around and clicks freely. Asks before changing files, running commands or using connected services, and is told to ask before sending, buying or deleting. A good place to start."
        case .ask: "Asks before every click, keystroke, file change and command. Slow, but you see each step first."
        case .locked: "Asks before everything, even reading a file. Turns off commands, connected services, texting, web search, changing its own code, and screen sharing in voice chats."
        }
    }
}

/// Files that hold secrets, or that run by themselves. Touching them asks at every level but Full Access.
public enum SensitivePaths {
    private static let secretFolders = [
        "/.ssh", "/.aws", "/.gnupg", "/.kube", "/.azure", "/.docker", "/.config/gcloud", "/.config/gh", "/.password-store",
        "/library/keychains", "/library/cookies", "/library/messages", "/library/mail", "/library/safari", "/library/group containers",
        "/library/containers", "/library/application support/google/chrome", "/library/application support/firefox",
        "/library/application support/bravesoftware", "/library/application support/microsoft edge", "/library/application support/arc",
        "/library/application support/1password", "/library/application support/bitwarden", "/library/application support/freefall",
    ]
    private static let startup = [
        "/.zshrc", "/.zshenv", "/.zprofile", "/.zlogin", "/.bashrc", "/.bash_profile", "/.profile", "/.gitconfig",
        "/library/launchagents", "/library/launchdaemons", "/library/preferences", "/library/scripts",
        "/library/application support/autodesk",
    ]
    private static let secretNames = #"^(\.env(\..*)?|\.netrc|\.npmrc|\.pypirc|\.git-credentials|credentials(\.json)?|id_(rsa|dsa|ecdsa|ed25519)|.*\.(pem|p12|pfx|key|keychain|keychain-db|kdbx|mobileprovision))$"#

    private static func inside(_ p: String, _ folders: [String]) -> Bool {
        folders.contains { f in p.hasSuffix(f) || p.contains(f + "/") }
    }

    /// Why touching `path` needs a yes, or nil. Follows links, and ignores case as the Mac's disk does.
    public static func risk(_ path: String, writing: Bool) -> String? {
        let u = FileTools.url(path)
        for p in Set([u.path, u.resolvingSymlinksInPath().path]).map({ $0.lowercased() }) {
            let name = (p as NSString).lastPathComponent
            if inside(p, secretFolders) || name.range(of: secretNames, options: .regularExpression) != nil { return "may hold passwords, keys or private messages" }
            if writing {
                if inside(p, startup) { return "can change what runs on this Mac by itself" }
                if ["/system/", "/library/", "/usr/", "/bin/", "/sbin/", "/etc/", "/private/etc/", "/applications/"].contains(where: { p.hasPrefix($0) }) { return "is part of the system or an installed app" }
            }
        }
        return nil
    }

    /// The same, for every path a file tool was given.
    public static func risk(tool: String, _ a: JSON) -> String? {
        let writing = FileTools.changing.contains(tool)
        return ["path", "from", "to"].compactMap { a[$0] as? String }.compactMap { risk($0, writing: writing) }.first
    }
}

/// Addresses that may carry credentials: https only, or plain http to this Mac.
public enum SafeURL {
    public static func ok(_ u: URL) -> Bool {
        guard let scheme = u.scheme?.lowercased(), let host = u.host?.lowercased(), !host.isEmpty, u.user == nil else { return false }
        return scheme == "https" || (scheme == "http" && ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host))
    }
    public static func parse(_ s: String?) -> URL? { s.flatMap(URL.init(string:)).flatMap { ok($0) ? $0 : nil } }
}

/// Text for an approval box. Says so when something is too long to show, so nothing hides past the end.
func shownForApproval(_ s: String, _ max: Int) -> String {
    s.count <= max ? s : s.prefix(max) + "\n\n⚠️ \(s.count - max) more characters are not shown."
}
