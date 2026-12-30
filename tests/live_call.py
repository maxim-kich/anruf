"""One real call through the real server and speech models, in a throwaway data folder. OpenAI is played by fake_openai.py;
with `--real` it uses your ChatGPT sign-in from the app (open the app first, so the sign-in is fresh)."""
import fake_openai as fake
import json, os, sqlite3, subprocess, sys, tempfile, time, wave, urllib.error, urllib.request
from datetime import datetime
D = os.path.expanduser("~/Library/Application Support/Anruf"); H = tempfile.mkdtemp(); T = "test-token"
for n in ("models", "venv"): os.symlink(f"{D}/{n}", f"{H}/{n}")
env = {**os.environ, "ANRUF_HOME": H, "ANRUF_TOKEN": T}
if "--real" in sys.argv:  # only the short-lived token: renewing it here would end the app's own sign-in
    a = json.load(open(D + "/chatgpt.json")); assert a["expires"] > time.time() + 600, "open the app and start a call first"
    json.dump({**a, "refresh_token": "not copied"}, os.fdopen(os.open(H + "/chatgpt.json", os.O_CREAT | os.O_WRONLY, 0o600), "w"))
else: fake.sign_in(H); env["ANRUF_FAKE_OPENAI"] = fake.start()
p = subprocess.Popen([D + "/venv/bin/python", os.path.join(os.path.dirname(os.path.abspath(__file__)), "../app/server.py")], env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
port = json.loads(p.stdout.readline())["port"]
def req(path, body=None, tok=T):
    b = None if body is None else body if isinstance(body, bytes) else json.dumps(body).encode()
    return urllib.request.urlopen(urllib.request.Request(f"http://127.0.0.1:{port}{path}", b, {"X-Token": tok}), timeout=80)
def rss():
    kids = {}
    for l in subprocess.run(["ps", "-axo", "pid=,ppid=,rss=,comm="], capture_output=True, text=True).stdout.splitlines():
        a = l.split(None, 3); kids.setdefault(int(a[1]), []).append((int(a[0]), int(a[2]), a[3].split("/")[-1]))
    out = [(n, r >> 10) for q, r, n in kids.get(os.getpid(), []) if q == p.pid]
    def walk(q):
        for c, r, n in kids.get(q, []): out.append((n, r >> 10)); walk(c)
    walk(p.pid); return out
def turn(path, body):
    t = time.time(); print()
    for line in req(path, body):
        o = json.loads(line); a = o.pop("audio", None); print(f"  {time.time()-t:.1f}s", json.dumps(o, ensure_ascii=False), f"[audio {len(a)*3//4//44100}s]" if a else "")
        assert "error" not in o
    return o
def speak(i, s):
    """Says it in real time, 0.1 s at a time like the page does, then takes the turn."""
    subprocess.run(["say", "-v", "Anna", "-o", H + "/a.wav", "--data-format=LEI16@16000", s], check=True)
    with wave.open(H + "/a.wav") as w: pcm = w.readframes(w.getnframes())
    speak.n += 1; q = f"?id={i}&u={speak.n}"; t = time.time(); seen = ""; slow = 0; print()
    for k in range(0, len(pcm), 3200):
        time.sleep(max(0, t + k / 32000 + .1 - time.time())); a = time.time()
        r = json.load(req("/api/hear" + q, pcm[k:k + 3200])); slow = max(slow, time.time() - a)
        now = f"{r['text']} | {r['open']}"
        if now != seen and now != " | ": print(f"  live {time.time()-t:.1f}s", now); seen = now
    print(f"  spoke {len(pcm)/32000:.1f}s, slowest live answer {slow*1000:.0f} ms"); assert seen
    return turn("/api/turn" + q, b"")
speak.n = 0
try:
    try: req("/api/state", tok="wrong"); print("AUTH HOLE")
    except urllib.error.HTTPError as e: print("wrong token ->", e.code)
    print("idle MB", rss())
    c = sqlite3.connect(H + "/anruf.db"); c.execute("INSERT INTO calls(kind,due,topic,repeat,status) VALUES('appointment',?,'das Wochenende','none','scheduled')", (time.time(),)); c.commit(); c.close()
    t = time.time(); e = json.loads(p.stdout.readline()); i = e["id"]; print("rang after %.1fs" % (time.time() - t), e)
    t = time.time(); req("/api/call", {"id": i, "action": "prepare"}); time.sleep(4)
    r = json.load(req("/api/call", {"id": i, "action": "answer"})); print("opening ready %.1fs after ringing started:" % (time.time() - t), r["reply"])
    speak(i, "Gestern ich bin mit meine Freundin nach Hamburg gefahren, weil wir wollten den Hafen sehen.")
    turn("/api/text", {"id": i, "text": "Gestern ich bin mit mein Freundin nach Hamburg gefahren.", "fix": True})
    a = speak(i, "Kannst du mich morgen um achtzehn Uhr wieder anrufen?"); print("  appointment:", a["appointment"] and datetime.fromtimestamp(a["appointment"]["due"]))
    print("in call MB", rss())
    b = speak(i, "Danke Karl, ich muss jetzt los. Tschüss!"); print("  hang_up", b["hang_up"])
    t = time.time(); v = json.load(req("/api/call", {"id": i, "action": "end"})); print("review %.1fs" % (time.time() - t), json.dumps(v, ensure_ascii=False, indent=1))
    time.sleep(2); print("after MB", rss())
finally:
    p.stdin.close(); print("server exit", p.wait(10))
