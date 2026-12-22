import Foundation

/// Runs short Python modelling scripts inside Autodesk Fusion, through a small add-in that
/// watches a private folder on this Mac. Nothing goes over the network.
public struct FusionBridge: Sendable {
    public var jobs: String
    public var addIns: String
    public var app = "Autodesk Fusion"

    public init(jobs: String? = nil, addIns: String? = nil) {
        let support = FileManager.default.homeDirectoryForCurrentUser.path + "/Library/Application Support"
        self.jobs = jobs ?? support + "/Midair/fusion"
        self.addIns = addIns ?? support + "/Autodesk/Autodesk Fusion 360/API/AddIns"
    }

    /// Why a script should be approved first, or nil. Modelling needs only adsk and math.
    public static func risk(_ code: String) -> String? {
        let rules = [(#"(?m)^\s*(import|from)\s+(?!adsk\b|math\b)"#, "uses more than Fusion's modelling tools"),
                     (#"\b(__\w+__|eval|exec|open|compile|getattr|globals)\b\s*[\(\.\[]?"#, "can reach outside the design"),
                     (#"\bimport\b[^\n]*,"#, "uses more than Fusion's modelling tools"),
                     (#"\.(deleteMe|close|executeTextCommand|terminate)\s*\("#, "can delete or close things in Fusion")]
        return rules.first { code.range(of: $0.0, options: .regularExpression) != nil }?.1
    }

    /// Puts the add-in in place. Returns true if it was new or changed.
    @discardableResult
    public func install() throws -> Bool {
        let fm = FileManager.default, dir = addIns + "/MidairBridge"
        try? fm.removeItem(atPath: addIns + "/FreefallBridge")   // from before the rename
        try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try fm.createDirectory(atPath: jobs, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: jobs)
        var changed = false
        for (name, text) in [("MidairBridge.py", Self.python), ("MidairBridge.manifest", Self.manifest)] {
            let p = dir + "/" + name
            if (try? String(contentsOfFile: p, encoding: .utf8)) != text {
                try text.write(toFile: p, atomically: true, encoding: .utf8); changed = true
            }
        }
        return changed
    }

    /// The add-in touches `alive` every second while Fusion is running it.
    public var connected: Bool {
        guard let a = try? FileManager.default.attributesOfItem(atPath: jobs + "/alive"), let d = a[.modificationDate] as? Date else { return false }
        return Date().timeIntervalSince(d) < 5
    }

    public func run(_ code: String, timeout: Double = 120) async -> String {
        do { try install() } catch { return "Failed: could not install the Fusion add-in: \(error.localizedDescription)" }
        if !connected {
            let running = !ShellSync.run(["/usr/bin/pgrep", "-f", "Autodesk Fusion.app/Contents/MacOS/Autodesk Fusion"]).isEmpty
            if !running { _ = ShellSync.run(["/usr/bin/open", "-a", app]) }
            let end = Date().addingTimeInterval(running ? 15 : 150)
            while !connected, Date() < end, !Task.isCancelled { try? await Task.sleep(for: .seconds(1)) }
            guard connected else {
                return "Failed: Fusion is open but the Midair add-in is not running in it. The user can turn it on in Fusion: Utilities > Add-Ins (Shift+S) > MidairBridge > Run, or restart Fusion after saving their work. Do not quit Fusion for them."
            }
        }
        let id = UUID().uuidString, job = jobs + "/\(id).py", out = jobs + "/\(id).txt"
        do {
            try code.write(toFile: job + ".tmp", atomically: true, encoding: .utf8)
            try FileManager.default.moveItem(atPath: job + ".tmp", toPath: job)
        } catch { return "Failed: \(error.localizedDescription)" }
        let end = Date().addingTimeInterval(timeout)
        while Date() < end, !Task.isCancelled {
            if let r = try? String(contentsOfFile: out, encoding: .utf8) {
                try? FileManager.default.removeItem(atPath: out)
                return r
            }
            try? await Task.sleep(for: .milliseconds(200))
        }
        try? FileManager.default.removeItem(atPath: job)
        return "Failed: Fusion did not answer. It may be showing a dialog or be in the middle of a command; look at the screen."
    }

    static let manifest = """
    {
      "autodeskProduct": "Fusion",
      "type": "addin",
      "id": "5b0c2d0e-6b7d-4a53-9d55-0f7e3ef7a001",
      "author": "Midair",
      "description": {"": "Lets the Midair app on this Mac build designs you ask for."},
      "version": "1.0",
      "supportedOS": "mac",
      "editEnabled": true,
      "runOnStartup": true
    }
    """

    static let python = #"""
    # Runs modelling scripts that the Midair app leaves in a private folder on this Mac.
    import adsk.core, adsk.fusion
    import glob, io, math, os, re, threading, time, traceback
    from contextlib import redirect_stdout

    JOBS = os.path.expanduser("~/Library/Application Support/Midair/fusion")
    OUT = os.path.expanduser("~/Documents/Midair Prints")
    EVENT = "MidairBridgeJob"
    app = adsk.core.Application.get()
    stopping = threading.Event()
    handler = None
    event = None


    def design():
        return adsk.fusion.Design.cast(app.activeProduct)


    def new_design():
        app.documents.add(adsk.core.DocumentTypes.FusionDesignDocumentType)
        d = design()
        d.designType = adsk.fusion.DesignTypes.ParametricDesignType
        return d.rootComponent


    def export_stl(name):
        os.makedirs(OUT, exist_ok=True)
        safe = re.sub(r"[^A-Za-z0-9 _-]", "", name).strip() or "design"
        path = os.path.join(OUT, safe + ".stl")
        n = 2
        while os.path.exists(path):
            path = os.path.join(OUT, "%s %d.stl" % (safe, n)); n += 1
        m = design().exportManager
        o = m.createSTLExportOptions(design().rootComponent, path)
        o.meshRefinement = adsk.fusion.MeshRefinementSettings.MeshRefinementHigh
        o.sendToPrintUtility = False
        if not m.execute(o):
            raise RuntimeError("Fusion could not export the STL")
        print("Exported " + path)
        return path


    def report():
        d = design()
        if not d:
            return "No design is open."
        lines = []
        bodies = list(d.rootComponent.bRepBodies)
        for occ in d.rootComponent.allOccurrences:
            bodies += list(occ.bRepBodies)
        for b in bodies:
            lo, hi = b.boundingBox.minPoint, b.boundingBox.maxPoint
            lines.append("%s: %.2f x %.2f x %.2f mm, volume %.2f cm3, %s" % (
                b.name, (hi.x - lo.x) * 10, (hi.y - lo.y) * 10, (hi.z - lo.z) * 10, b.volume,
                "solid" if b.isSolid else "NOT solid"))
        return "Bodies now: %d\n%s" % (len(bodies), "\n".join(lines))


    def run_job(path):
        with open(path, encoding="utf-8") as f:
            code = f.read()
        os.remove(path)
        out = io.StringIO()
        try:
            with redirect_stdout(out):
                exec(compile(code, "design", "exec"), {
                    "adsk": adsk, "math": math, "app": app, "design": design,
                    "new_design": new_design, "export_stl": export_stl, "__name__": "design"})
            status = "Done."
        except Exception:
            status = "Failed:\n" + traceback.format_exc(limit=-3)
        try:
            app.activeViewport.fit()
        except Exception:
            pass
        try:
            status += "\n" + out.getvalue() + report()
        except Exception:
            status += "\n" + out.getvalue()
        result = path[:-3] + ".txt"
        with open(result + ".tmp", "w", encoding="utf-8") as f:
            f.write(status)
        os.replace(result + ".tmp", result)


    class JobHandler(adsk.core.CustomEventHandler):
        def notify(self, args):
            for path in sorted(glob.glob(os.path.join(JOBS, "*.py"))):
                try:
                    run_job(path)
                except Exception:
                    app.log("Midair: " + traceback.format_exc())


    def watch():
        beat = 0
        while not stopping.wait(0.25):
            try:
                if time.time() - beat >= 1:
                    beat = time.time()
                    with open(os.path.join(JOBS, "alive"), "w") as f:
                        f.write(str(os.getpid()))
                if glob.glob(os.path.join(JOBS, "*.py")):
                    app.fireCustomEvent(EVENT, "")
            except Exception:
                pass


    def run(context):
        global handler, event
        os.makedirs(JOBS, mode=0o700, exist_ok=True)
        for old in glob.glob(os.path.join(JOBS, "*.py")) + glob.glob(os.path.join(JOBS, "*.txt")):
            os.remove(old)
        app.unregisterCustomEvent(EVENT)
        event = app.registerCustomEvent(EVENT)
        handler = JobHandler()
        event.add(handler)
        stopping.clear()
        threading.Thread(target=watch, daemon=True).start()


    def stop(context):
        stopping.set()
        app.unregisterCustomEvent(EVENT)
    """#
}
