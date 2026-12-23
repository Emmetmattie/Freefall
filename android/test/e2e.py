"""Drives the real app in an emulator, with a pretend model server in place of OpenRouter."""
import base64, http.server, json, os, re, subprocess, sys, threading, time
OUT = sys.argv[1]; os.makedirs(OUT, exist_ok=True)
APP = "io.github.emmetmattie.midair"; SERVICE = f"{APP}/{APP}.PhoneService"
seen, problems, step = [], [], [0]

def adb(*a, t=60, check=True):
    r = subprocess.run(["adb", *a], capture_output=True, timeout=t)
    if check and r.returncode: note(f"adb {a}: {(r.stderr + r.stdout).decode()[:900]}"); sys.exit(1)
    return r.stdout
def sh(c, **k): return adb("shell", c, **k).decode().strip()
def note(s): print("::error::" + s.replace("%", "%25").replace("\n", "%0A")[:3000], flush=True)      # shows on the run's page
def shot(name): open(f"{OUT}/{name}.png", "wb").write(adb("exec-out", "screencap", "-p"))
def expect(ok, what):
    print(("ok    " if ok else "WRONG ") + what, flush=True)
    if not ok: problems.append(what); note(what)
def find(screen, words, kind=""):
    for l in screen.split("\n"):
        m = re.match(r"(-?\d+),(-?\d+) ([^:]*): (.*)", l)
        if m and re.search(words, m[4], re.I) and kind in m[3]: return {"x": int(m[1]), "y": int(m[2])}
def call(name, /, **a): return {"id": f"c{step[0]}{name}", "type": "function", "function": {"name": name, "arguments": json.dumps(a)}}

def model(body):
    """What the pretend model does next, given what the app sent."""
    last = body["messages"][-1]["content"]; screen = last[0]["text"]; n = step[0]; step[0] += 1
    results = [m["content"] for m in body["messages"] if m["role"] == "tool"]; seen.append(screen)
    pics = [p for m in body["messages"] if isinstance(m["content"], list) for p in m["content"] if p["type"] == "image_url"]
    if n == 0:
        expect(len(pics) == 1, "sends a picture of the screen")
        jpg = base64.b64decode(pics[0]["image_url"]["url"].split(",")[1]); open(f"{OUT}/sent.jpg", "wb").write(jpg)
        expect(jpg[:2] == b"\xff\xd8" and len(jpg) > 5000, f"the picture is a real JPEG ({len(jpg)//1024} KB)")
        expect("open settings please" in screen, "sends the request"); return [call("open_app", name="Settings")]
    expect(len(pics) == 1, "keeps only the newest picture")
    if n == 1:
        expect(results[-1] == "Done." and "settings" in screen.lower(), "opened Settings")
        p = find(screen, r"^search"); expect(p is not None, "sees the search box"); return [call("tap", **p)] if p else None
    if n == 2: return [call("wait", seconds=1), call("type", text="display", replace=True)]
    if n == 3:
        expect(results[-1] == "Done.", f"typed ({results[-1]})"); expect(bool(re.search(r"text box[^:]*: display", screen)), "the text is in the box")
        return [call("swipe", x1=200, y1=800, x2=200, y2=400), call("key", name="home")]
    if n == 4:
        expect(results[-2:] == ["Done.", "Done."], f"swiped and went home ({results[-2:]})"); return [call("open_link", url="tel:911"), call("key", name="home")]
    if n == 5:
        expect(results[-2].startswith("Failed") and results[-1].startswith("Skipped"), "refuses a phone link, and skips what follows")
        return [call("confirm", question="Pretend to send a message to Sam?")]
    if n == 6: expect(results[-1] == "The user allowed it.", f"Allow works ({results[-1]})"); return [call("confirm", question="Pretend to delete everything?")]
    if n == 7: expect(results[-1] == "The user said no.", f"Don't allow works ({results[-1]})"); return None
    return [call("wait", seconds=5)]          # the task that gets stopped

class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        if step[0] == 0: expect(self.headers["Authorization"] == "Bearer test-key" and body["model"] == "test/model", "uses the key and model")
        try: calls = model(body)
        except Exception as e: problems.append("script"); note(f"test script at step {step[0]}: {e!r}"); calls = None
        m = {"role": "assistant", "content": None if calls else "All finished."}
        if calls: m["tool_calls"] = calls
        b = json.dumps({"choices": [{"message": m}], "usage": {"cost": 0.001}}).encode()
        self.send_response(200); self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)

def tell(extra=""):
    o = sh(f"am broadcast -n {APP}/.TestReceiver {extra}"); m = re.search(r'data="(.*)"', o, re.S); return m[1] if m else o
def until(f, seconds):
    end = time.time() + seconds
    while time.time() < end:
        if f(): return True
        time.sleep(.5)
    return False

sys.excepthook = lambda t, v, b: note("".join(__import__("traceback").format_exception(t, v, b))[-2500:])
threading.Thread(target=http.server.ThreadingHTTPServer(("0.0.0.0", 8765), H).serve_forever, daemon=True).start()
W, Ht = map(int, re.findall(r"(\d+)x(\d+)", sh("wm size"))[-1]); D = int(re.findall(r"\d+", sh("wm density"))[-1]) / 160
sh(f"pm grant {APP} android.permission.RECORD_AUDIO")
sh(f"am start -W -n {APP}/.MainActivity"); time.sleep(2); shot("1-setup")
expect(tell("--es savekey secret-123") == "key ok", "the key survives encryption")
expect("secret-123" not in sh(f"run-as {APP} cat shared_prefs/midair.xml"), "the key isn't readable on disk")
sh(f"settings put secure enabled_accessibility_services {SERVICE}; settings put secure accessibility_enabled 1")
expect(until(lambda: tell() != "off", 20), "the service turns on"); sh("input keyevent HOME"); time.sleep(1); shot("2-cloud")
tell('--es task "open settings please"')
until(lambda: step[0] >= 3, 40); shot("3-working")
right, low = W - 62 * D, Ht - 76 * D
expect(until(lambda: step[0] >= 6, 60), "gets to the question"); time.sleep(2); shot("4-asking"); sh(f"input tap {right:.0f} {low:.0f}")
expect(until(lambda: step[0] >= 7, 20), "asks again"); time.sleep(2); sh(f"input tap {right - 105 * D:.0f} {low:.0f}")
expect(until(lambda: "answer=All finished." in tell(), 20), "finishes with the answer"); shot("5-answer")
before = step[0]; tell('--es task "wait forever"'); until(lambda: step[0] > before, 20); time.sleep(1)
sh(f"input tap {W - 50 * D:.0f} {25 * D:.0f}"); time.sleep(1)
expect(tell().startswith("busy=false"), "Stop stops it"); at = step[0]; time.sleep(7); expect(step[0] == at, "and nothing more is sent")
sh(f"am start -W -n {APP}/.ListenActivity"); time.sleep(2); shot("6-listening")
crash = adb("logcat", "-d", "-b", "crash").decode(); mine = APP in crash
if mine: note(crash[-2900:])
expect(not mine, "no crashes")
if problems: open(f"{OUT}/screens.txt", "w").write("\n=====\n".join(seen)); note(f"steps {step[0]}, {tell()}\n" + "\n---\n".join(s[:900] for s in seen[-3:]))
sys.exit(1 if problems else 0)
