import Foundation

/// Direct file access for the agent. Nothing here is permanent: deleting moves an item
/// to the Trash, and overwriting a file moves the old version to the Trash first.
public enum FileTools {
    public static let names: Set<String> = ["list_files", "read_file", "write_file", "move_file", "trash_file", "make_folder", "search_files"]
    /// Tools that change something on disk.
    public static let changing: Set<String> = ["write_file", "move_file", "trash_file", "make_folder"]

    static let maxRead = 200_000
    static let maxList = 300

    /// Accepts absolute paths, ~ paths and paths relative to the home folder.
    public static func url(_ path: String) -> URL {
        let p = (path.isEmpty ? "~" : path as NSString).expandingTildeInPath
        let full = p.hasPrefix("/") ? p : FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(p).path
        return URL(fileURLWithPath: full).standardizedFileURL
    }

    /// One line for an approval prompt.
    public static func describe(_ name: String, _ a: JSON) -> String {
        let p = a["path"] as? String ?? ""
        switch name {
        case "write_file": return (a["append"] as? Bool == true ? "Add to " : "Write ") + p + "\n\n" + shownForApproval(a["content"] as? String ?? "", 1500)
        case "move_file": return "Move \(a["from"] as? String ?? "") to \(a["to"] as? String ?? "")"
        case "trash_file": return "Move \(p) to the Trash"
        case "make_folder": return "Make the folder \(p)"
        case "read_file": return "Read \(p) and send its text to the AI"
        case "list_files": return "List \(p.isEmpty ? "your home folder" : p)"
        case "search_files": return "Search \(p) for “\(a["query"] as? String ?? "")”"
        default: return "\(name) \(p)"
        }
    }

    /// Runs one tool. Errors come back as text for the model.
    public static func run(_ name: String, _ a: JSON) -> String {
        do { return try perform(name, a) } catch { return "Failed: \(error.localizedDescription)" }
    }

    static func perform(_ name: String, _ a: JSON) throws -> String {
        let fm = FileManager.default
        let path = a["path"] as? String ?? ""
        switch name {
        case "list_files":
            let u = url(path)
            let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
            let items = try fm.contentsOfDirectory(at: u, includingPropertiesForKeys: keys,
                                                   options: a["show_hidden"] as? Bool == true ? [] : [.skipsHiddenFiles])
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            if items.isEmpty { return "\(u.path) is empty." }
            var lines = items.prefix(maxList).map { i -> String in
                let v = try? i.resourceValues(forKeys: Set(keys))
                if v?.isDirectory == true { return i.lastPathComponent + "/" }
                let size = ByteCountFormatter.string(fromByteCount: Int64(v?.fileSize ?? 0), countStyle: .file)
                let date = v?.contentModificationDate.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? ""
                return "\(i.lastPathComponent)  (\(size), \(date))"
            }
            if items.count > maxList { lines.append("…and \(items.count - maxList) more.") }
            return "\(u.path):\n" + lines.joined(separator: "\n")

        case "read_file":
            let u = url(path)
            let h = try FileHandle(forReadingFrom: u)
            defer { try? h.close() }
            let data = try h.read(upToCount: maxRead + 1) ?? Data()
            let total = (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? data.count
            guard let text = String(data: data.prefix(maxRead), encoding: .utf8) else {
                return "\(u.lastPathComponent) is not a text file (\(total) bytes). Open it in an app to see it."
            }
            return total > maxRead ? text + "\n[Only the first \(maxRead) bytes of \(total) are shown.]" : text

        case "write_file":
            let u = url(path)
            let content = a["content"] as? String ?? ""
            try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            if a["append"] as? Bool == true, fm.fileExists(atPath: u.path) {
                let h = try FileHandle(forWritingTo: u)
                defer { try? h.close() }
                try h.seekToEnd(); try h.write(contentsOf: Data(content.utf8))
                return "Added \(content.utf8.count) bytes to \(u.path)."
            }
            var note = ""
            if fm.fileExists(atPath: u.path) {
                try trash(u)
                note = " The previous version is in the Trash."
            }
            try Data(content.utf8).write(to: u)
            return "Wrote \(content.utf8.count) bytes to \(u.path).\(note)"

        case "move_file":
            let from = url(a["from"] as? String ?? "")
            var to = url(a["to"] as? String ?? "")
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: to.path, isDirectory: &isDir), isDir.boolValue { to.appendPathComponent(from.lastPathComponent) }
            if fm.fileExists(atPath: to.path) { return "Failed: \(to.path) already exists. Trash it first or pick another name." }
            try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.moveItem(at: from, to: to)
            return "Moved to \(to.path)."

        case "trash_file":
            let u = url(path)
            guard fm.fileExists(atPath: u.path) else { return "Failed: \(u.path) does not exist." }
            try trash(u)
            return "Moved \(u.path) to the Trash."

        case "make_folder":
            let u = url(path)
            try fm.createDirectory(at: u, withIntermediateDirectories: true)
            return "Made \(u.path)."

        case "search_files":
            let query = a["query"] as? String ?? ""
            guard !query.isEmpty else { return "Failed: give a query." }
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
            p.arguments = (a["by_name"] as? Bool == false ? [] : ["-name"]) + [query, "-onlyin", url(path).path]
            let out = Pipe()
            p.standardOutput = out; p.standardError = Pipe()
            try p.run()
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            let hits = String(decoding: data, as: UTF8.self).split(separator: "\n")
            if hits.isEmpty { return "Nothing found for “\(query)”." }
            return hits.prefix(100).joined(separator: "\n") + (hits.count > 100 ? "\n…and \(hits.count - 100) more." : "")

        default:
            return "Unknown file tool."
        }
    }

    private static func trash(_ u: URL) throws {
        try FileManager.default.trashItem(at: u, resultingItemURL: nil)
    }
}
