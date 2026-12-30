"""Speech worker. Lives only during a call, so its memory is given back afterwards.
One JSON request per stdin line, one JSON answer per stdout line."""
import base64, ctypes as C, json, os, sys, wave


HERE = os.path.dirname(os.path.abspath(__file__))
# Inside the app, or next to the source when tests run it from there
LIB = next((p for p in (os.path.join(HERE, "../../Frameworks/libtinyasr.dylib"), os.path.join(HERE, "../dist/Anruf.app/Contents/Frameworks/libtinyasr.dylib")) if os.path.exists(p)), "libtinyasr.dylib")


class Ears:
    """TinyASR (Rust, C API): text while they speak, then the final text. One utterance at a time."""

    def __init__(self, models):
        L, P, self.err = C.CDLL(LIB), C.c_void_p, C.create_string_buffer(512)
        for name, res, args in (
                ("load_file", P, [C.c_char_p, C.c_char_p, C.c_char_p, C.c_size_t]),
                ("session_new", P, [P, C.c_char_p, P, C.c_uint32, C.c_int, C.c_char_p, C.c_size_t]),
                ("session_push", C.c_char_p, [P, P, C.c_size_t]),
                ("session_finish", C.c_char_p, [P]), ("session_free", None, [P])):
            f = getattr(L, "tinyasr_" + name)
            f.restype, f.argtypes = res, args
        path = lambda n: os.path.join(models, n).encode()
        self.L, self.s, self.u = L, None, None
        self.m = self._ok(L.tinyasr_load_file(path("fr-de.tzf"), path("silero_vad.onnx"), self.err, 512))

    def _ok(self, p):
        if not p:
            raise RuntimeError(self.err.value.decode())
        return p

    def _take(self, events):
        for e in json.loads(events or b"[]"):
            if e["type"] == "commit":
                self.sure, self.open = self.sure + e["words"], []
            elif e["type"] == "replace":
                self.sure, self.open = e["words"], []
            elif e["type"] == "partial":
                self.open = e["open"] + e["tail"]

    def reset(self):
        if self.s:
            self.L.tinyasr_session_free(self.s)
        self.s = self.u = None

    def hear(self, u, pcm):
        """u names the utterance; a new name starts afresh. pcm: 16 kHz mono 16-bit."""
        if u != self.u or not self.s:
            self.reset()
            self.s, self.u = self._ok(self.L.tinyasr_session_new(self.m, b"de", None, 0, 0, self.err, 512)), u
            self.sure, self.open = [], []
        n = len(pcm) // 2
        if n:
            x = (C.c_float * n)(*(v / 32768 for v in memoryview(pcm)[:n * 2].cast("h")))
            self._take(self.L.tinyasr_session_push(self.s, x, n))
        return text(self.sure), text(self.open)

    def finish(self, u, pcm):
        self.hear(u, pcm)
        self._take(self.L.tinyasr_session_finish(self.s))
        t = text(self.sure + self.open)
        self.reset()
        return t


def text(words):
    return "".join(("" if w.get("join") else " ") + w["text"].strip() for w in words).strip()


def main():
    out = os.fdopen(os.dup(1), "w")
    os.dup2(2, 1)  # library chatter must not mix with answers
    from piper_tts import PiperVoice, SynthesisConfig
    models = os.path.join(sys.argv[1], "models")
    ears, voice = Ears(models), PiperVoice.load(os.path.join(models, "voice.onnx"))

    def say(o):
        out.write(json.dumps(o) + "\n")
        out.flush()

    say({"ready": True})
    for line in sys.stdin:
        try:
            r = json.loads(line)
            if r["op"] == "tts":
                with wave.open(r["path"], "wb") as w:
                    voice.synthesize_wav(r["text"], w, syn_config=SynthesisConfig(length_scale=1 / r.get("speed", 1)))
                say({"ok": True})
            elif r["op"] == "hear":
                sure, still_open = ears.hear(r["u"], base64.b64decode(r["pcm"]))
                say({"text": sure, "open": still_open})
            else:
                say({"text": ears.finish(r["u"], base64.b64decode(r["pcm"]))})
        except Exception as e:
            say({"error": f"{type(e).__name__}: {e}"})


if __name__ == "__main__":
    main()
