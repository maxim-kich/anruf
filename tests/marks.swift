// Which words get marked as mistakes. Run: swiftc app/Model.swift tests/marks.swift -parse-as-library -o "$TMPDIR/marks" && "$TMPDIR/marks"
import Foundation
let env = ProcessInfo.processInfo.environment
let testing = true  // main.swift, where this lives, is not part of this test
@main struct Marks {
    static func main() {
        func check(_ said: String, _ better: String, _ wrong: [String], _ new: [String]) {
            let f = Fix(said: said, better: better, rule: nil, why: ""), c = f.changed
            let w = c.wrong.sorted().map { Fix.words(said)[$0] }, n = c.new.sorted().map { Fix.words(better)[$0] }
            print(w == wrong && n == new ? "ok  " : "FAIL", said, w, n)
        }
        check("mit mein Bruder.", "mit meinem Bruder", ["mein"], ["meinem"])
        check("Ich habe gegangen nach Hamburg", "Ich bin nach Hamburg gegangen.", ["habe", "gegangen"], ["bin", "gegangen."])
        check("ich brauche Hilfe", "Ich brauche Hilfe.", [], [])
        check("Ich gehe Schule", "Ich gehe zur Schule", [], ["zur"])
        let t = "Gestern war ich da, mit mein Bruder und mein Hund.", f = [Fix(said: "mit mein Bruder", better: "mit meinem Bruder", rule: nil, why: ""), Fix(said: "nicht gesagt", better: "x", rule: nil, why: "")]
        print(Fix.wrong(in: t, f) == [5] ? "ok   in the sentence" : "FAIL in the sentence \(Fix.wrong(in: t, f))")
    }
}
