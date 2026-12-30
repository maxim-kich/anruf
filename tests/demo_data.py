"""Fills a throwaway ANRUF_HOME with made-up calls, for screens.sh."""
import json, os, sys, time
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "../app"))
import server
a = server.App(lambda e: None); a.set({"surprise": True, "about": "Ich bin Koch und spiele gern Gitarre.\nIch will Vorstellungsgespräche üben."}); a.db.put("onboarded", True)
db, now = a.db, time.time()
call = "INSERT INTO calls(kind,due,topic,repeat,status,started,ended,review) VALUES(?,?,?,?,?,?,?,?)"
db.run(call, "appointment", now + 90000, "Vorstellungsgespräch üben", "none", "scheduled", None, None, None)
db.run(call, "appointment", now + 200000, "", "weekly", "scheduled", None, None, None)
rev = {"summary": "Ihr habt über ein Wochenende in Hamburg gesprochen.", "went_well": "Du hast auch selbst eine Frage gestellt.", "practice": [{"task": "Ich fahre mit ___ (mein) Bruder.", "answer": "Ich fahre mit meinem Bruder."}],
       "words": [{"de": "der Hafen", "meaning": "wo Schiffe ankommen"}], "facts": [], "next_topic": "Boote", "seconds": 360, "answers": 9, "questions": 3, "level": "A2", "scores": {"grammar": 58, "vocabulary": 66, "fluency": 71, "understanding": 88}, "natural": [],
       "mistakes": [{"rule": "Perfekt mit sein", "fixes": [{"said": "Ich habe gegangen", "better": "Ich bin gegangen", "rule": "Perfekt mit sein", "why": "Verben der Bewegung bilden das Perfekt mit „sein“."}]}]}
i = db.run(call, "surprise", now - 9000, "", "none", "done", now - 9000, now - 8640, json.dumps(rev))
db.run(call, "surprise", now - 95000, "", "none", "missed", None, None, None)
db.run(call, "manual", now - 180000, "", "none", "done", now - 180000, now - 179700, json.dumps(rev))
for role, text, cor in (("karl", "Na, wie war dein Wochenende?", []), ("you", "Ich habe gegangen nach Hamburg.", [{"said": "Ich habe gegangen nach Hamburg", "better": "Ich bin nach Hamburg gefahren", "rule": "Perfekt mit sein", "why": "Verben der Bewegung bilden das Perfekt mit „sein“."}])):
    db.run("INSERT INTO turns(call,role,text,corrections) VALUES(?,?,?,?)", i, role, text, json.dumps(cor))
for f in ("Hat einen Bruder in Hamburg", "Lernt Gitarre"):
    db.run("INSERT INTO facts(text,created) VALUES(?,?)", f, now)
