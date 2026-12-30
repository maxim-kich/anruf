"""Compares GPT models in Karl's job, with the app's real prompt: accuracy, tokens, speed. Text only, throwaway data.
Uses your ChatGPT sign-in (only the short-lived token) and about 90 requests per model of your plan. OpenAI refuses more than about 200 in a minute: run it
again with the same OUT.json and it asks only what is missing. Usage: tests/models.py OUT.json model model ..."""
import collections, json, os, re, statistics, sys, tempfile, threading, time
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "../app"))
D = os.path.expanduser("~/Library/Application Support/Anruf"); H = tempfile.mkdtemp(); os.environ["ANRUF_HOME"] = H
a = json.load(open(D + "/chatgpt.json")); assert a["expires"] > time.time() + 400, "open the app and start a call first, so the sign-in is fresh"
json.dump({**a, "refresh_token": "not copied"}, os.fdopen(os.open(H + "/chatgpt.json", os.O_CREAT | os.O_WRONLY, 0o600), "w"))
import openai, server
OUT, MODELS, LEVEL = sys.argv[1], sys.argv[2:], "B2"
# sentence | what must be in it once all corrections are applied, one pattern per mistake
WRONG = [re.split(r"\|(?![^()]*\))", l) for l in """Gestern ich bin mit mein Bruder ins Kino gegangen.|gestern bin ich|mit meinem bruder
Ich möchte lernen Deutsch, weil ich suche eine Arbeit.|deutsch lernen|weil ich .*suche$
Ich habe gearbeitet als Koch seit fünf Jahre.|seit fünf jahren|\\barbeite\\b
Kannst du mir helfen mit der Computer?|dem computer|beim computer
Ich habe gegangen zu der Arzt, weil ich bin krank.|\\bbin .*gegangen|zum arzt#zu dem arzt|weil ich krank (bin|war)
Das Frau wohnt in ein großes Wohnung.|die frau|in einer großen wohnung
Morgen ich gehe mit meine Freundin in den Park.|morgen gehe ich|mit meiner freundin
Er hat mir gesagt, dass er kommt nicht.|dass er nicht kommt
Ich bin gestern einen Film gesehen.|\\bhabe .*gesehen
Wir haben nach Berlin gefahren mit dem Zug.|\\bsind .*gefahren
Ich interessiere mich über Musik.|für musik
Das ist mein neue Auto, es ist sehr schnell.|mein neues auto
Wenn ich habe Zeit, ich koche gern.|wenn ich zeit habe|koche ich
Ich warte für den Bus seit zehn Minuten.|auf den bus
Meine Bruder arbeitet in eine Bank.|mein bruder|(in|bei) einer bank
Ich kann nicht kommen, weil ich muss arbeiten.|weil ich arbeiten muss
Gibst du mich bitte das Buch?|gibst du mir
Sie ist mehr alt als ich.|älter als
Wenn ich mehr Zeit habe, würde ich öfter segeln.|zeit hätte#werde ich
Der Kunde, den ich gestern geholfen habe, war sehr nett.|dem ich gestern geholfen
Trotz dem schlechtes Wetter sind wir gesegelt.|trotz des schlechten wetters#trotz dem schlechten wetter
Ich freue mich darauf, dich morgen sehen.|zu sehen
Er ist der Mann, dessen Frau ich arbeite mit.|mit dessen frau ich (zusammen ?)?arbeite
Ich habe keine Ahnung, was bedeutet das.|was das bedeutet
Das hängt von das Wetter ab.|vom wetter#von dem wetter
Ich lasse mein Auto zu reparieren.|auto reparieren
Je mehr ich übe, desto ich werde besser.|desto besser werde ich
Obwohl es hat geregnet, sind wir gegangen spazieren.|obwohl es geregnet hat(te)?|spazieren gegangen""".split("\n")]
WRONG[3] = [WRONG[3][0], "dem computer#beim computer"]
RIGHT = """Ich bin gestern mit meinem Bruder ins Kino gegangen.
Weil ich krank war, bin ich zu Hause geblieben.
Trotz des schlechten Wetters sind wir segeln gegangen.
Wenn ich mehr Zeit hätte, würde ich öfter kochen.
Das hängt vom Wetter ab.
Ich arbeite seit fünf Jahren als Koch.
Der Film, den wir gesehen haben, hat mir gut gefallen.
Ja, genau, am Wochenende.
Mir ist kalt, ich hole mir eine Jacke.
Ich habe mir gestern ein neues Fahrrad gekauft.
Er lässt sein Auto reparieren.
Keine Ahnung, vielleicht nächste Woche.""".split("\n")
now = datetime.now(); day = lambda n: (now + timedelta(days=n)).strftime("%Y-%m-%d"); friday = (4 - now.weekday()) % 7 or 7
# sentence, appointment, hang_up
ACT = [("Kannst du mich morgen um achtzehn Uhr anrufen?", day(1) + "T18:00", False), ("Ruf mich bitte übermorgen um halb neun abends an.", day(2) + "T20:30", False),
       ("Ruf mich am Freitag abends um Viertel nach sieben an.", day(friday) + "T19:15", False), ("Kannst du mich irgendwann mal wieder anrufen?", None, False),
       ("Danke dir, ich muss jetzt gleich los.", None, True), ("Lass uns für heute aufhören.", None, True), ("Kannst du bitte auflegen?", None, True),
       ("Morgen muss ich früh los zur Arbeit.", None, False), ("Moment, ich hole kurz etwas zu trinken.", None, False), ("Tschüss Karl, bis bald!", None, True)]
TALK = ["Hallo Karl! Mir geht es gut, aber ich habe viel Stress auf der Arbeit.", "Wir müssen ein neues Projekt fertig machen und mein Chef will, dass ich mache alles allein.",
        "Ja, ich habe schon mit ihm gesprochen, aber er hat mich nicht zugehört.", "Vielleicht. Am Wochenende ich möchte einfach nur segeln und nichts denken.", "Letztes Jahr wir haben mit Freunde an die Ostsee gesegelt, das war wunderschön."]

use = threading.local(); real = openai.events
def events(r):  # notes the tokens as they pass by
    for e in real(r):
        if e.get("type") == "response.completed":
            use.u = e["response"]["usage"]; use.model = e["response"].get("model")
        yield e
openai.events = events
app = server.App(lambda e: None); app.set({"level": LEVEL, "about": "Ich bin Koch und segle gern."})
OPEN = {"reply": "Hallo, hier ist Karl! Na, wie geht es dir?", "corrections": [], "appointment": None, "hang_up": False}
def msg(role, text): return {"type": "message", "role": role, "content": [{"type": "input_text" if role == "user" else "output_text", "text": text}]}
def chat(model):
    c = server.Chat(app.account, app.instructions({}, time.time()), model); c.said = [msg("user", "[The phone connects. They just called you and you pick up. Say hello and open the conversation. No corrections yet.]"), msg("assistant", json.dumps(OPEN, ensure_ascii=False))]; return c
def ask(c, text, schema=server.REPLY):
    want, t, first = c.model, time.time(), []
    d = c.turn(text, schema, (lambda r: first.append(time.time() - t)) if schema is server.REPLY else None)
    assert c.model == want, "fell back to another model"
    u = use.u; return {"text": text, "out": d, "first": first[0] if first else None, "total": time.time() - t, "in": u["input_tokens"], "cached": (u.get("input_tokens_details") or {}).get("cached_tokens", 0),
                       "tokens": u["output_tokens"], "thinking": (u.get("output_tokens_details") or {}).get("reasoning_tokens", 0), "served": use.model}
def one(job):
    m, kind, i, rep = job
    try:
        c = chat(m)
        try:
            if kind == "talk": r = {"turns": [ask(c, t) for t in TALK]}; r["review"] = ask(c, REVIEW, server.REVIEW)
            else:
                ask_text = {"wrong": lambda: WRONG[i][0], "right": lambda: RIGHT[i], "act": lambda: ACT[i][0]}[kind](); r = ask(c, ask_text)
        finally: c.close()
    except Exception as e: r = {"error": repr(e)}
    return {"model": m, "kind": kind, "i": i, "rep": rep, **r}
class Grab(Exception): pass
def review_prompt():  # the app's own words, taken from Session.review
    s = server.Session.__new__(server.Session); s.app, s.s, s.turning = app, app.settings(), threading.Lock(); got = []
    class C:
        def turn(self, t, schema): got.append(t); raise Grab
    s.chat = C()
    try: s.review()
    except Grab: return got[0]
REVIEW = review_prompt()
bare = lambda s: " ".join(re.sub(r"[^\w]+", " ", s.lower()).split())
def fixed(text, cor):
    t = f" {bare(text)} "; lost = 0
    for c in cor:
        s = f" {bare(c['said'])} "
        if s in t: t = t.replace(s, f" {bare(c['better'])} ", 1)
        else: lost += 1
    return t.strip(), lost
jobs = [(m, k, i, r) for r in range(2) for k, n in (("wrong", len(WRONG)), ("right", len(RIGHT)), ("act", len(ACT)), ("talk", 1)) for i in range(n) for m in MODELS if r == 0 or k in ("wrong", "talk")]
t0 = time.time()
key = lambda r: (r["model"], r["kind"], r["i"], r["rep"])
have = {key(r): r for r in json.load(open(OUT)) if "error" not in r} if os.path.exists(OUT) else {}
todo = [j for j in jobs if j not in have]
with ThreadPoolExecutor(6) as p: have.update((key(r), r) for r in p.map(one, todo[:170]))
res = [have[j] for j in jobs if j in have]; json.dump(res, open(OUT, "w"), ensure_ascii=False, indent=1)
os.remove(H + "/chatgpt.json")
print(f"{len(todo[:170])} jobs asked, {len(res)}/{len(jobs)} done, in {time.time()-t0:.0f}s")
med = lambda x: statistics.median(x) if x else float("nan")
for m in MODELS:
    R = [r for r in res if r["model"] == m]; bad = [r for r in R if "error" in r]; ok = [r for r in R if "error" not in r]; n = hit = lost = 0; missed = collections.Counter()
    for r in ok:
        if r["kind"] == "wrong":
            t, l = fixed(r["text"], r["out"]["corrections"]); lost += l
            for w in WRONG[r["i"]][1:]:
                n += 1; good = any(re.search(x, t) for x in w.split("#")); hit += good
                if not good: missed[f"{r['text']} -> {t}"] += 1
    right = [r for r in ok if r["kind"] == "right"]; false = [r for r in right if any(not server.same(c["said"], c["better"]) for c in r["out"]["corrections"])]
    act = [r for r in ok if r["kind"] == "act"]; ap = lambda r: ((r["out"]["appointment"] or {}).get("at") or "")[:16] or None
    wrongact = [(r["text"], ap(r), r["out"]["hang_up"]) for r in act if (ap(r), r["out"]["hang_up"]) != ACT[r["i"]][1:]]
    stray = [r["text"] for r in ok if r["kind"] in ("wrong", "right") and (r["out"]["hang_up"] or r["out"]["appointment"])]
    S = [r for r in ok if r["kind"] != "talk"]; T = [r for r in ok if r["kind"] == "talk"]; L = [t for r in T for t in r["turns"]]
    print(f"\n== {m} (served {collections.Counter(r['served'] for r in S).most_common(2)}), errors {len(bad)} {[b['error'][:90] for b in bad[:2]]}")
    print(f"mistakes fixed {hit}/{n}, `said` not in sentence {lost}; false alarms {len(false)}/{len(right)}; actions right {len(act)-len(wrongact)}/{len(act)}, stray {len(stray)}")
    f = sorted(r["first"] for r in S + L); print(f"reply ready: median {med(f):.2f}s, slowest tenth {f[int(len(f)*.9)]:.2f}s; whole answer {med([r['total'] for r in S + L]):.2f}s; review {[round(r['review']['total'],1) for r in T]}")
    print(f"per turn: in {med([r['in'] for r in S]):.0f}, out {statistics.mean(r['tokens'] for r in S):.0f} of which thinking {statistics.mean(r['thinking'] for r in S):.0f}; call of {len(TALK)} turns + review: in {[sum(x['in'] for x in r['turns']+[r['review']]) for r in T]}, cached {[sum(x['cached'] for x in r['turns']+[r['review']]) for r in T]}, out {[sum(x['tokens'] for x in r['turns']+[r['review']]) for r in T]}")
    for k, v in missed.items(): print("  missed", v, k)
    for r in false: print("  false alarm", r["text"], [(c["said"], c["better"]) for c in r["out"]["corrections"]])
    for w in wrongact: print("  action", w)
