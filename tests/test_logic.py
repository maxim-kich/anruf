import io, json, os, random, sys, tempfile, time, unittest, zipfile
from datetime import datetime, timedelta
os.environ["ANRUF_HOME"] = tempfile.mkdtemp()
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "../app"))
import memory, schedule, server, speech
from openai import partial_reply

at = lambda *a: datetime(2027, 1, *a).timestamp()  # 2027-01-04 is a Monday


class T(unittest.TestCase):
    def setUp(self):
        p = os.path.join(server.HOME, "anruf.db")
        if os.path.exists(p): os.remove(p)
        self.ev = []; self.app = server.App(self.ev.append); self.db = self.app.db
        self.app.sched.rng = random.Random(1)

    def sup(self, st="scheduled"): return self.db.all("SELECT * FROM calls WHERE kind='surprise' AND status=?", st)
    def appt(self, t, rep="none"): return self.db.run("INSERT INTO calls(kind,due,topic,repeat,status) VALUES('appointment',?,'x',?,'scheduled')", t, rep)

    def test_surprises_stay_in_window_and_apart(self):
        for seed in range(200):
            self.app.sched.rng = random.Random(seed); self.db.run("DELETE FROM calls"); self.db.put("settings", {"surprise": True, "per_day": 5})
            self.app.sched.plan_surprises(at(4, 0, 1), force=True)
            d = sorted(c["due"] for c in self.sup())
            self.assertEqual(len(d), 5); self.assertTrue(at(4, 10) <= d[0] and d[-1] <= at(4, 19))
            self.assertTrue(all(b - a >= schedule.GAP for a, b in zip(d, d[1:])))

    def test_surprises_planned_once_and_not_on_weekend_or_when_off(self):
        s = self.app.sched; self.db.put("settings", {"surprise": True})
        s.plan_surprises(at(4, 9)); a = self.sup(); s.plan_surprises(at(4, 9, 5)); self.assertEqual(a, self.sup())
        s.plan_surprises(at(9, 9)); self.assertEqual(self.sup(), [])
        self.db.put("settings", {"surprise": False}); s.plan_surprises(at(11, 9)); self.assertEqual(self.sup(), [])
        self.db.put("settings", {"surprise": True}); s.plan_surprises(at(11, 18, 55), force=True); self.assertEqual(self.sup(), [])

    def test_ring_miss_retry_once(self):
        self.db.put("settings", {"surprise": False}); i = self.appt(at(4, 12)); s = self.app.sched
        s.tick(at(4, 11, 59)); self.assertEqual(self.ev, [])
        s.tick(at(4, 12)); self.assertEqual(self.ev[0]["id"], i)
        s.tick(at(4, 12, 1)); self.assertEqual(self.ev[1]["event"], "missed")
        s.tick(at(4, 12, 6)); self.assertEqual(self.ev[2]["event"], "ring"); s.tick(at(4, 12, 7)); s.tick(at(4, 12, 13))
        self.assertEqual([e["event"] for e in self.ev], ["ring", "missed"] * 2)

    def test_asleep_and_repeat(self):
        self.db.put("settings", {"surprise": False}); self.appt(at(8, 12), "weekdays"); s = self.app.sched  # Friday
        s.tick(at(8, 15)); self.assertEqual(self.ev, [])
        n = self.db.all("SELECT * FROM calls WHERE status='scheduled'"); self.assertEqual([c["due"] for c in n], [at(11, 12)])
        s.tick(at(11, 12, 5)); self.assertEqual(len(self.ev), 1)
        self.assertEqual(self.db.one("SELECT COUNT(*) n FROM calls WHERE status='scheduled'")["n"], 1)

    def test_two_due_ring_one_at_a_time(self):
        self.db.put("settings", {"surprise": False}); self.appt(at(4, 12)); self.appt(at(4, 12)); self.app.sched.tick(at(4, 12)); self.assertEqual(len(self.ev), 1)

    def test_repeat_keeps_wall_clock_over_dst(self):
        t = schedule.next_repeat(datetime(2027, 3, 27, 18).timestamp(), "daily", 0); self.assertEqual(datetime.fromtimestamp(t), datetime(2027, 3, 28, 18))

    def test_busy_postpones_then_skips(self):
        i = self.db.run("INSERT INTO calls(kind,due,topic,repeat,status) VALUES('surprise',?,'','none','ringing')", at(4, 12)); s = self.app.sched
        s.postpone(self.app.call(i), at(4, 12)); self.assertEqual(self.app.call(i)["due"], at(4, 12, 20))
        s.postpone(self.app.call(i), at(4, 18, 50)); self.assertEqual(self.app.call(i)["status"], "skipped")

    def test_settings_validation(self):
        for bad in ({"from": "19:00", "to": "10:00"}, {"per_day": 99}, {"nope": 1}, {"level": "Z"}, {"from": "25:00"}):
            with self.assertRaises(ValueError): self.app.set(bad)
        self.app.set({"level": "B1", "speed": 1}); self.assertEqual(self.app.settings()["level"], "B1")

    def test_appointment_validation(self):
        now = time.time(); f = lambda d: {"at": (datetime.now() + d).isoformat()}
        self.assertTrue(server.valid_appointment(f(timedelta(hours=1)), now))
        for b in (f(-timedelta(hours=1)), f(timedelta(days=900)), {"at": "morgen"}, {}): self.assertIsNone(server.valid_appointment(b, now))

    def test_chatgpt_import(self):
        c = json.dumps([{"title": "Old", "update_time": 1}, {"title": "New", "update_time": 2}, {"title": None}]).encode()
        b = io.BytesIO()
        with zipfile.ZipFile(b, "w") as z: z.writestr("x/conversations-000.json", c); z.writestr("user.json", "{}")
        self.assertEqual(memory.parse_chatgpt(b.getvalue())["titles"], ["New", "Old"]); self.assertEqual(memory.parse_chatgpt(c)["titles"], ["New", "Old"])
        self.assertEqual(memory.parse_chatgpt("Mag Käse".encode())["text"], "Mag Käse")
        for bad in (b"", b"[]", b"[broken"):
            with self.assertRaises(ValueError): memory.parse_chatgpt(bad)

    def test_secrets_removed(self):
        for s in ("key sk-abcdefghijklmnop123", "password: hunter2", "ghp_" + "a" * 30): self.assertIn("[entfernt]", memory.scrub(s))

    def test_partial_reply(self):
        self.assertIsNone(partial_reply('{"reply":"Hal')); self.assertEqual(partial_reply('{"reply":"Er sagt \\"ja\\"","corr'), 'Er sagt "ja"')

    def test_own_words(self):
        self.db.put("settings", {**self.app.settings(), "use_codex": True}); self.assertNotIn("use_codex", self.app.settings())  # saved by an older version
        f = lambda: self.app.instructions({}, time.time())
        self.app.set({"about": "  "}); self.assertNotIn("their_note", f())
        self.app.set({"about": "Mag Boote. " + "x" * 9000}); self.assertIn("Mag Boote.", f()); self.assertEqual(len(self.app.settings()["about"]), 4000)

    def test_review_numbers(self):
        i = self.db.run("INSERT INTO calls(kind,due,topic,repeat,status,started,ended) VALUES('manual',0,'','none','done',100,190)"); f = lambda r: {"said": "a", "better": "b", "rule": r, "why": ""}
        for t, c in (("Wie geht es dir?", [f("Perfekt mit sein")]), ("Gut.", [f("Dativ nach mit"), f("dativ nach mit")]), ("Ja.", [])): self.db.run("INSERT INTO turns(call,role,text,corrections) VALUES(?,'you',?,?)", i, t, json.dumps(c))
        s = server.Session.__new__(server.Session); s.app, s.call = self.app, self.app.call(i); n = s.numbers()
        self.assertEqual((n["seconds"], n["answers"], n["questions"]), (90, 3, 1)); self.assertEqual([(m["rule"], len(m["fixes"])) for m in n["mistakes"]], [("Dativ nach mit", 2), ("Perfekt mit sein", 1)])

    def test_live_words(self):
        e = speech.Ears.__new__(speech.Ears); e.sure, e.open = [], []; w = lambda *a: [{"text": t} for t in a]
        e._take(json.dumps([{"type": "partial", "open": w("Gestern"), "tail": w("ich")}])); self.assertEqual((speech.text(e.sure), speech.text(e.open)), ("", "Gestern ich"))
        e._take(json.dumps([{"type": "commit", "words": w("Gestern", "ich")}, {"type": "partial", "open": w("bin"), "tail": []}, {"type": "eou", "p": .2}])); self.assertEqual((speech.text(e.sure), speech.text(e.open)), ("Gestern ich", "bin"))
        e._take(json.dumps([{"type": "commit", "words": w("bin.")}])); self.assertEqual((speech.text(e.sure), speech.text(e.open)), ("Gestern ich bin.", ""))
        self.assertEqual(speech.text([{"text": "da"}, {"text": "bei", "join": True}]), "dabei")


unittest.main()
