import Foundation

/// Slices models with Bambu Studio's command line, using its own printer, process and
/// filament profiles (flattened, since the command line does not follow "inherits").
public struct BambuSlicer: Sendable {
    public var app: String
    public var profileRoots: [String]      // folders holding machine/, process/, filament/
    public var outDir: String

    public init(app: String = "/Applications/BambuStudio.app/Contents/MacOS/BambuStudio",
                profileRoots: [String]? = nil, outDir: String? = nil) {
        self.app = app
        let support = FileManager.default.homeDirectoryForCurrentUser.path + "/Library/Application Support/BambuStudio"
        self.profileRoots = profileRoots ?? [support + "/system/BBL"]
        self.outDir = outDir ?? FileManager.default.homeDirectoryForCurrentUser.path + "/Documents/Freefall Prints"
    }

    public var installed: Bool { FileManager.default.isExecutableFile(atPath: app) }

    // MARK: profiles

    public struct Profiles: Sendable { public var machine: String, process: String, filament: String }

    /// Every profile of a kind, by name.
    public func index(_ kind: String) -> [String: JSON] {
        var out: [String: JSON] = [:]
        for root in profileRoots {
            let dir = root + "/" + kind
            for f in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] where f.hasSuffix(".json") {
                guard let d = FileManager.default.contents(atPath: dir + "/" + f),
                      let j = (try? JSONSerialization.jsonObject(with: d)) as? JSON,
                      let name = j["name"] as? String else { continue }
                out[name] = j
            }
        }
        return out
    }

    /// A profile with everything it inherits filled in.
    public static func flatten(_ name: String, in idx: [String: JSON]) -> JSON? {
        guard let j = idx[name] else { return nil }
        var out: JSON = [:]
        if let parent = j["inherits"] as? String, !parent.isEmpty {
            guard let p = flatten(parent, in: idx) else { return nil }
            out = p
        }
        for (k, v) in j { out[k] = v }
        out["inherits"] = nil
        return out
    }

    private static func compatible(_ j: JSON, _ machine: String) -> Bool {
        (j["compatible_printers"] as? [String])?.contains(machine) ?? false
    }

    private static func words(_ s: String) -> [String] {
        s.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "." }.map(String.init)
    }

    /// Picks the profiles for "A1", "PLA", and an optional quality like "0.12mm" or "fine".
    public func choose(printer: String, material: String, quality: String?, nozzle: String = "0.4") throws -> Profiles {
        let machines = index("machine"), processes = index("process"), filaments = index("filament")
        func flat(_ n: String, _ i: [String: JSON]) -> JSON { Self.flatten(n, in: i) ?? [:] }

        // Printer: "A1" must not match "A1 mini"; an exact model name wins.
        let want = printer.lowercased().replacingOccurrences(of: "bambu lab", with: "").trimmingCharacters(in: .whitespaces)
        let printable = machines.keys.filter { flat($0, machines)["instantiation"] as? String != "false" }
        let byModel = printable.filter { n in
            let model = (flat(n, machines)["printer_model"] as? String ?? "").lowercased()
                .replacingOccurrences(of: "bambu lab", with: "").trimmingCharacters(in: .whitespaces)
            return model == want
        }
        let candidates = byModel.isEmpty ? printable.filter { $0.lowercased().contains(want) } : byModel
        guard let machine = candidates.first(where: { $0.contains("\(nozzle) nozzle") }) ?? candidates.sorted().first else {
            throw SliceError("No Bambu Studio printer profile matches “\(printer)”.")
        }

        // Filament: compatible with that printer and matching the material; Bambu's own "Basic" first.
        let m = Self.words(material)
        let fits = filaments.keys.filter { n in
            let f = flat(n, filaments)
            guard f["instantiation"] as? String != "false", Self.compatible(f, machine) else { return false }
            let w = Set(Self.words(n))
            return m.allSatisfy { w.contains($0) }
        }
        func rank(_ n: String) -> Int {
            var r = 0
            if n.hasPrefix("Bambu ") { r -= 4 }
            if n.contains(" Basic") { r -= 2 }
            if n.hasPrefix("Generic ") { r -= 1 }
            if n.contains("Support") || n.contains("HF") || n.contains("CF") { r += 3 }
            return r
        }
        guard let filament = fits.sorted(by: { (rank($0), $0) < (rank($1), $1) }).first else {
            throw SliceError("No \(material) filament profile fits the \(machine).")
        }

        // Process: compatible, matching the quality asked for, "0.20mm Standard" by default.
        let procs = processes.keys.filter { n in
            let p = flat(n, processes)
            return p["instantiation"] as? String != "false" && Self.compatible(p, machine)
        }
        let q = (quality ?? "").lowercased()
        let named: [String: String] = ["fine": "0.12mm", "high": "0.12mm", "detail": "0.12mm", "fast": "0.28mm",
                                       "draft": "0.28mm", "quick": "0.28mm", "strong": "0.20mm Strength", "standard": "0.20mm Standard"]
        let key = named.first { q.contains($0.key) }?.value ?? (q.isEmpty ? "0.20mm Standard" : q)
        let process = procs.first { $0.lowercased().hasPrefix(key.lowercased()) && $0.contains("Standard") }
            ?? procs.first { $0.lowercased().hasPrefix(key.lowercased()) }
            ?? procs.first { $0.hasPrefix("0.20mm Standard") }
            ?? procs.sorted().first
        guard let process else { throw SliceError("No print profile fits the \(machine).") }
        return Profiles(machine: machine, process: process, filament: filament)
    }

    // MARK: colours

    public static let colours: [String: String] = [
        "white": "#FFFFFF", "black": "#000000", "grey": "#8E9089", "gray": "#8E9089", "silver": "#A6A9AA",
        "red": "#C12E1F", "orange": "#FF6A13", "yellow": "#F4EE2A", "green": "#00AE42", "blue": "#0A2989",
        "light blue": "#0086D6", "cyan": "#0086D6", "purple": "#5E43B7", "pink": "#F55A74", "brown": "#9D432C",
        "beige": "#F7E6DE", "gold": "#E4BD68", "clear": "#FFFFFF", "transparent": "#FFFFFF",
    ]
    public static func hex(_ colour: String?) -> String? {
        guard let c = colour?.lowercased().trimmingCharacters(in: .whitespaces), !c.isEmpty else { return nil }
        if c.hasPrefix("#"), c.count == 7 { return c.uppercased() }
        return colours[c] ?? colours.first { c.contains($0.key) }?.value
    }

    // MARK: slicing

    public struct Result: Sendable {
        public var file: String, profiles: Profiles, plate: String, minutes: Int?, grams: Double?
        public var summary: String {
            var s = "Sliced into \(file)\nPrinter: \(profiles.machine)\nSettings: \(profiles.process)\nFilament: \(profiles.filament)\nBuild plate: \(plate)"
            if let m = minutes { s += "\nTime: about " + (m >= 60 ? "\(m / 60) h \(m % 60) min" : "\(m) min") }
            if let g = grams { s += String(format: "\nFilament used: %.1f g", g) }
            return s
        }
    }

    /// Bambu Studio's name for a build plate; nil if it isn't one we know.
    public static func plateName(_ s: String) -> String? {
        let p = s.lowercased()
        if p.contains("textured") { return "Textured PEI Plate" }
        if p.contains("supertack") { return "Supertack Plate" }
        if p.contains("cool") { return "Cool Plate" }
        if p.contains("engineering") { return "Engineering Plate" }
        if p.contains("high temp") || p.contains("smooth") { return "High Temp Plate" }
        return nil
    }

    public func slice(model: String, printer: String, material: String, colour: String?, quality: String?, plate: String? = nil) async throws -> Result {
        guard installed else { throw SliceError("Bambu Studio is not installed in Applications.") }
        let path = (model as NSString).expandingTildeInPath
        guard FileManager.default.fileExists(atPath: path) else { throw SliceError("No file at \(path).") }
        let ext = (path as NSString).pathExtension.lowercased()
        guard ["stl", "3mf", "obj", "step", "stp", "amf"].contains(ext) else {
            throw SliceError("Bambu Studio can't slice .\(ext) files. Export the model as STL, 3MF or STEP first.")
        }
        let p = try choose(printer: printer, material: material, quality: quality)
        // Without this the command line assumes a Cool Plate, and the bed temperature is wrong.
        var bed = Self.flatten(p.machine, in: index("machine"))?["default_bed_type"] as? String ?? "Textured PEI Plate"
        if let plate, !plate.isEmpty {
            guard let known = Self.plateName(plate) else { throw SliceError("Unknown build plate “\(plate)”.") }
            bed = known
        }

        let work = NSTemporaryDirectory() + "freefall-slice-" + UUID().uuidString.prefix(8)
        try FileManager.default.createDirectory(atPath: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: work) }
        func write(_ kind: String, _ name: String, _ file: String) throws -> String {
            guard var j = Self.flatten(name, in: index(kind)) else { throw SliceError("Missing profile \(name).") }
            j["from"] = "system"
            if kind == "process" { j["curr_bed_type"] = bed }
            let out = work + "/" + file
            try JSONSerialization.data(withJSONObject: j).write(to: URL(fileURLWithPath: out))
            return out
        }
        let m = try write("machine", p.machine, "machine.json")
        let pr = try write("process", p.process, "process.json")
        let f = try write("filament", p.filament, "filament.json")

        try FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
        let base = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        let out = outDir + "/" + base + ".gcode.3mf"
        try? FileManager.default.removeItem(atPath: out)

        var cmd = [app, "--orient", "1", "--arrange", "1", "--ensure-on-bed", "--slice", "0",
                   "--load-settings", "\(m);\(pr)", "--load-filaments", f]
        if let hex = Self.hex(colour) { cmd += ["--filament-colour", hex] }
        cmd += ["--export-3mf", "sliced.gcode.3mf", "--outputdir", work, path]
        let line = cmd.map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " ")
        let log = await Shell.run(line, in: work, timeout: 600)

        let sliced = work + "/sliced.gcode.3mf"
        if FileManager.default.fileExists(atPath: sliced) {
            try await Self.repair(sliced, in: work)
            // Bambu Studio must be able to open its own file before we call it done.
            let check = await Shell.run("'\(app)' --info '\(sliced)'", in: work, timeout: 120)
            if check.contains("Loading of a model file failed") || check.contains("run found error") {
                throw SliceError("Bambu Studio sliced it but can't reopen the result.")
            }
            try FileManager.default.moveItem(atPath: sliced, toPath: out)
        }
        guard FileManager.default.fileExists(atPath: out) else {
            var why = String(log.suffix(800))
            if let d = FileManager.default.contents(atPath: work + "/result.json"),
               let j = (try? JSONSerialization.jsonObject(with: d)) as? JSON, let e = j["error_string"] as? String { why = e }
            throw SliceError("Bambu Studio could not slice it: \(why)")
        }
        // From the sliced file itself: the same totals Bambu Studio shows.
        let info = ShellSync.run(["/usr/bin/unzip", "-p", out, "Metadata/slice_info.config"])
        let minutes = Self.total("prediction", in: info).map { Int(($0 / 60).rounded()) }
        let grams = Self.total("weight", in: info)
        return Result(file: out, profiles: p, plate: bed, minutes: minutes, grams: grams)
    }

    /// Bambu Studio's command line writes quotes unescaped inside attributes
    /// (value=""Bambu Lab A1""), which makes the file unreadable. Escapes them.
    static func escapeQuotes(_ xml: String) -> String {
        xml.components(separatedBy: "\n").map { line in
            guard let a = line.range(of: " value=\""), let z = line.range(of: "\"/>", options: .backwards),
                  a.upperBound <= z.lowerBound else { return line }
            let v = line[a.upperBound..<z.lowerBound].replacingOccurrences(of: "\"", with: "&quot;")
            return line[..<a.upperBound] + v + line[z.lowerBound...]
        }.joined(separator: "\n")
    }

    static func repair(_ file: String, in work: String) async throws {
        let name = "Metadata/model_settings.config"
        let xml = ShellSync.run(["/usr/bin/unzip", "-p", file, name])
        let fixed = escapeQuotes(xml)
        guard !xml.isEmpty, fixed != xml else { return }
        try FileManager.default.createDirectory(atPath: work + "/Metadata", withIntermediateDirectories: true)
        try fixed.write(toFile: work + "/" + name, atomically: true, encoding: .utf8)
        let r = await Shell.run("/usr/bin/zip -q '\(file)' '\(name)'", in: work, timeout: 60)
        guard r.hasSuffix("exit code 0)") else { throw SliceError("Could not repair the sliced file: \(r)") }
    }

    /// Adds up one number (seconds or grams) over every plate in slice_info.config.
    static func total(_ key: String, in info: String) -> Double? {
        let mark = "key=\"\(key)\" value=\""
        let v = info.components(separatedBy: mark).dropFirst().compactMap { Double($0.prefix { $0 != "\"" }) }
        return v.isEmpty ? nil : v.reduce(0, +)
    }
}

public struct SliceError: Error, LocalizedError {
    public let message: String
    public init(_ m: String) { message = m }
    public var errorDescription: String? { message }
}

enum ShellSync {
    static func run(_ argv: [String]) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: argv[0])
        p.arguments = Array(argv.dropFirst())
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return "" }
        let d = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: d, as: UTF8.self)
    }
}
