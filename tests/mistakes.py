"""Does the recogniser keep a learner's mistakes, or silently fix them? Synthetic voices written to files, nothing is played."""
import os, re, subprocess, sys, tempfile, wave
from concurrent.futures import ThreadPoolExecutor
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "../app"))
from speech import Ears
D = os.path.expanduser("~/Library/Application Support/Anruf/models")
SAID = """Gestern ich bin mit mein Bruder ins Kino gegangen.|ich bin mit,mein bruder
Ich möchte lernen Deutsch, weil ich suche eine Arbeit.|lernen deutsch,ich suche
Ich habe gearbeitet als Koch seit fünf Jahre.|gearbeitet als,fünf jahre
Kannst du mir helfen mit der Computer?|der computer
Ich habe gegangen zu der Arzt, weil ich bin krank.|habe gegangen,zu der arzt,ich bin krank
Das Frau wohnt in ein großes Wohnung.|das frau,ein großes
Morgen ich gehe mit meine Freundin in den Park.|ich gehe,meine freundin
Er hat mir gesagt, dass er kommt nicht.|kommt nicht
Ich bin gestern einen Film gesehen.|bin gestern
Wir haben nach Berlin gefahren mit dem Zug.|haben nach,gefahren mit
Ich interessiere mich über Musik.|über musik
Das ist mein neue Auto, es ist sehr schnell.|neue auto
Wenn ich habe Zeit, ich koche gern.|habe zeit,ich koche
Ich warte für den Bus seit zehn Minuten.|für den bus
Meine Bruder arbeitet in eine Bank.|meine bruder,eine bank
Ich kann nicht kommen, weil ich muss arbeiten.|muss arbeiten
Gibst du mich bitte das Buch?|mich bitte
Sie ist mehr alt als ich.|mehr alt"""
norm = lambda s: " ".join(re.sub(r"[^\w]+", " ", s.lower()).split())
ears, tmp = Ears(D), tempfile.TemporaryDirectory()
jobs = [(v, i, *l.split("|")) for v in ("Anna", "Eddy (German (Germany))", "Flo (German (Germany))", "Reed (German (Germany))") for i, l in enumerate(SAID.split("\n"))]
path = lambda j: f"{tmp.name}/{j[0].split()[0]}{j[1]}.wav"
with ThreadPoolExecutor(4) as p:
    list(p.map(lambda j: subprocess.run(["say", "-v", j[0], "-o", path(j), "--data-format=LEI16@16000", j[2]], check=True), jobs))
kept = total = verbatim = 0
for j in jobs:
    with wave.open(path(j)) as w:
        heard = ears.finish(path(j), bytes(9600) + w.readframes(w.getnframes()) + bytes(9600))
    marks = j[3].split(","); k = sum(f" {m} " in f" {norm(heard)} " for m in marks)
    kept += k; total += len(marks); verbatim += norm(heard) == norm(j[2])
    if k < len(marks): print(f"{j[0].split()[0]:5} {j[2]}\n   -> {heard}")
print(f"mistakes kept {kept}/{total}, whole sentences verbatim {verbatim}/{len(jobs)}")
