"""When to ring. Pure logic over the database, so it can be tested with a fake clock."""
import random
from datetime import datetime, timedelta

LATE = 15 * 60       # laptop was asleep: ring if at most this late
RING = 40            # seconds until a call counts as missed
GAP = 45 * 60        # minimum distance between surprise calls
REPEATS = ("none", "daily", "weekdays", "weekly")


def window(day, s):
    def at(hm):
        h, m = map(int, hm.split(":"))
        return day.replace(hour=h, minute=m, second=0, microsecond=0).timestamp()
    return at(s["from"]), at(s["to"])


def next_repeat(due, repeat, now):
    if repeat == "none":
        return None
    d = datetime.fromtimestamp(due)
    while True:
        d += timedelta(days=7 if repeat == "weekly" else 1)
        if d.timestamp() > now and not (repeat == "weekdays" and d.weekday() > 4):
            return d.timestamp()


def pick(n, lo, hi, taken, rng=random):
    out = []
    for _ in range(300):
        if len(out) >= n or hi <= lo:
            break
        t = rng.uniform(lo, hi)
        if all(abs(t - x) >= GAP for x in out + taken):
            out.append(t)
    return sorted(out)


class Scheduler:
    def __init__(self, db, settings, emit, rng=random):
        self.db, self.settings, self.emit, self.rng = db, settings, emit, rng

    def plan_surprises(self, now, force=False):
        s, day = self.settings(), datetime.fromtimestamp(now)
        key = day.strftime("%Y-%m-%d")
        if not force and self.db.get("planned_day") == key:
            return
        self.db.run("DELETE FROM calls WHERE kind='surprise' AND status='scheduled'")
        self.db.put("planned_day", key)
        if not s["surprise"] or day.weekday() not in s["days"]:
            return
        lo, hi = window(day, s)
        midnight = day.replace(hour=0, minute=0, second=0, microsecond=0).timestamp()
        had = self.db.one("SELECT COUNT(*) n FROM calls WHERE kind='surprise' AND due>=? AND due<=?", midnight, now)["n"]
        taken = [r["due"] for r in self.db.all("SELECT due FROM calls WHERE status='scheduled'")]
        for t in pick(s["per_day"] - had, max(lo, now + 600), hi, taken, self.rng):
            self.db.run("INSERT INTO calls(kind,due,topic,repeat,status) VALUES('surprise',?,'','none','scheduled')", t)

    def postpone(self, c, now, minutes=20):
        """You're busy: a surprise call tries later today, or not at all."""
        _, hi = window(datetime.fromtimestamp(now), self.settings())
        t = now + minutes * 60
        ok = t <= hi
        self.db.run("UPDATE calls SET status=?,due=? WHERE id=?", "scheduled" if ok else "skipped", t if ok else c["due"], c["id"])

    def follow_up(self, c, now):
        t = next_repeat(c["due"], c["repeat"], now)
        if t:
            self.db.run("INSERT INTO calls(kind,due,topic,repeat,status) VALUES('appointment',?,?,?,'scheduled')", t, c["topic"], c["repeat"])
            self.db.run("UPDATE calls SET repeat='none' WHERE id=?", c["id"])

    def missed(self, c, now):
        self.db.run("UPDATE calls SET status='missed' WHERE id=?", c["id"])
        if c["kind"] == "appointment" and not c["retried"]:  # one more try, like a person would
            self.db.run("INSERT INTO calls(kind,due,topic,repeat,status,retried) VALUES('appointment',?,?,'none','scheduled',1)", now + 300, c["topic"])

    def tick(self, now):
        self.plan_surprises(now)
        for c in self.db.all("SELECT * FROM calls WHERE status='ringing'"):
            if now - c["rang"] > RING:
                self.missed(c, now)
                self.emit({"event": "missed", "id": c["id"]})
        busy = self.db.one("SELECT 1 FROM calls WHERE status IN('ringing','active')")
        for c in self.db.all("SELECT * FROM calls WHERE status='scheduled' AND due<=? ORDER BY due", now):
            if now - c["due"] > LATE:
                if c["kind"] == "surprise":
                    self.postpone(c, now, self.rng.randint(5, 30))
                else:
                    self.follow_up(c, now)
                    self.db.run("UPDATE calls SET status='missed' WHERE id=?", c["id"])
            elif not busy:
                self.follow_up(c, now)
                self.db.run("UPDATE calls SET status='ringing',rang=? WHERE id=?", now, c["id"])
                self.emit({"event": "ring", "id": c["id"], "kind": c["kind"], "topic": c["topic"]})
                busy = True
