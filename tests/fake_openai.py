"""Plays OpenAI on this Mac, so tests need no account, no internet and no plan: sign-in, tokens, models and the Responses API.
Strict on purpose: it refuses what the real preview refuses. Prints its address; `python fake_openai.py HOME` also signs HOME in."""
import base64, hashlib, json, os, re, secrets, subprocess, sys, tempfile, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlencode, urlparse

BANNED = {"background", "conversation", "max_output_tokens", "max_tool_calls", "metadata", "moderation", "multi_agent", "prompt", "prompt_cache_retention", "safety_identifier", "temperature", "top_logprobs", "top_p", "truncation", "user", "previous_response_id"}
SCOPE = "chatgpt.tokens.use.direct email offline_access openid profile resource.invoke"
enc = lambda b: base64.urlsafe_b64encode(b).decode().rstrip("=")
tmp = tempfile.mkdtemp(); KEY = tmp + "/k.pem"
subprocess.run(["/usr/bin/openssl", "genrsa", "-out", KEY, "2048"], check=True, capture_output=True)
MOD = subprocess.run(["/usr/bin/openssl", "rsa", "-in", KEY, "-noout", "-modulus"], check=True, capture_output=True, text=True).stdout.strip().split("=")[1]
JWK = {"kty": "RSA", "kid": "1", "alg": "RS256", "e": "AQAB", "n": enc(bytes.fromhex(MOD))}
S = {"codes": {}, "refresh": {}, "access": set(), "fail": [], "log": [], "scope": SCOPE, "deny": False, "sub": "user-1"}


def jwt(claims):
    h = f"{enc(json.dumps({'alg': 'RS256', 'kid': '1'}).encode())}.{enc(json.dumps(claims).encode())}"
    return h + "." + enc(subprocess.run(["/usr/bin/openssl", "dgst", "-sha256", "-sign", KEY], input=h.encode(), check=True, capture_output=True).stdout)


def tokens(client):
    a, r = "at-" + secrets.token_hex(8), "rt-" + secrets.token_hex(8)
    S["access"].add(a); S["refresh"][r] = client
    return {"access_token": a, "refresh_token": r, "expires_in": 3600, "scope": S["scope"], "token_type": "Bearer"}


def answer(schema, text):
    if "summary" in schema["properties"]:
        return {"summary": "Ihr habt über deinen Tag gesprochen.", "went_well": "Du hast ganze Sätze benutzt.", "level": "A2", "scores": {"grammar": 60, "vocabulary": 70, "fluency": 65, "understanding": 140},
                "natural": [], "practice": [{"task": "Ich ___ zum Arzt gegangen.", "answer": "Ich bin zum Arzt gegangen."}], "words": [{"de": "der Arzt", "meaning": "hilft kranken Menschen"}], "facts": ["Du warst beim Arzt."], "next_topic": "Gesundheit"}
    d = {"reply": "Ach so! Und wie geht es dir jetzt?", "corrections": [], "appointment": None, "hang_up": False}
    if text.startswith("["): d["reply"] = "Hallo, hier ist Karl! Wie war dein Tag?"
    if "habe gegangen" in text: d["corrections"] = [{"said": "habe gegangen", "better": "bin gegangen", "rule": "Perfekt mit sein", "why": "Bei „gehen“ steht im Perfekt „sein“."}]
    if "wieder anrufen" in text: d.update(reply="Klar, ich rufe dich morgen um 18 Uhr an.", appointment={"at": time.strftime("%Y-%m-%dT18:00", time.localtime(time.time() + 86400)), "topic": "Wochenende"})
    if re.search(r"los|[Tt]schüss", text): d.update(reply="Alles klar, bis bald!", hang_up=True)
    return d


class H(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def log_message(self, *a): pass
    def out(self, code, body, head=()):
        b = json.dumps(body).encode(); self.send_response(code); self.send_header("Content-Length", str(len(b)))
        for k, v in head: self.send_header(k, v)
        self.end_headers(); self.wfile.write(b)
    def bearer(self): return self.headers.get("Authorization", "").removeprefix("Bearer ") in S["access"]
    def do_GET(self):
        u = urlparse(self.path); q = {k: v[0] for k, v in parse_qs(u.query).items()}
        if u.path == "/.well-known/jwks.json": return self.out(200, {"keys": [JWK]})
        if u.path == "/v1/models": return self.out(200, {"models": [{"slug": "gpt-6.1-sol", "display_name": "GPT-6.1 Sol", "visibility": "list"}, {"slug": "x", "visibility": "hide"}]}) if self.bearer() else self.out(401, {})
        if u.path == "/api/accounts/authorize":
            assert q["response_type"] == "code" and q["code_challenge_method"] == "S256" and q["resource"] == "https://api.openai.com/v1" and q["ext_agent_host_id"].startswith("urn:uuid:")
            assert set(q["scope"].split()) == set(SCOPE.split()) and re.fullmatch(r"http://127\.0\.0\.1:\d+/auth/callback", q["redirect_uri"])
            new = q["client_id"] == "dynamic_agent_client"; assert new == ("agent_name_hint" in q)
            S["log"].append(q)
            if S["deny"]: return self.out(302, {}, [("Location", q["redirect_uri"] + "?" + urlencode({"error": "access_denied", "state": q["state"]}))])
            c, client = secrets.token_hex(8), "oaiapp_1" if new else q["client_id"]; S["codes"][c] = (client, q)
            return self.out(302, {}, [("Location", q["redirect_uri"] + "?" + urlencode({"code": c, "state": q["state"], **({"client_id": client} if new else {})}))])
        self.out(404, {})
    def do_POST(self):
        raw = self.rfile.read(int(self.headers["Content-Length"])).decode(); u = urlparse(self.path).path
        if u == "/v1/responses": return self.talk(json.loads(raw))
        q = {k: v[0] for k, v in parse_qs(raw).items()}
        if u == "/api/accounts/oauth/revoke": S["refresh"].pop(q["token"], None); return self.out(200, {})
        if u != "/api/accounts/oauth/token": return self.out(404, {})
        if q["grant_type"] == "refresh_token":
            if S["refresh"].pop(q["refresh_token"], None) != q["client_id"]: return self.out(400, {"error": {"code": "refresh_token_reused"}})
            return self.out(200, tokens(q["client_id"]))
        client, a = S["codes"].pop(q["code"], (None, None))
        if client != q["client_id"] or a["redirect_uri"] != q["redirect_uri"] or enc(hashlib.sha256(q["code_verifier"].encode()).digest()) != a["code_challenge"]: return self.out(400, {"error": "invalid_grant"})
        self.out(200, {**tokens(client), "id_token": jwt({"iss": "https://auth.openai.com", "aud": client, "sub": S["sub"], "email": "test@example.com", "nonce": a["nonce"], "exp": time.time() + 3600})})
    def talk(self, d):
        S["log"].append(d)
        if not self.bearer(): return self.out(401, {"detail": "not signed in"})
        if S["fail"]: return self.out(*S["fail"].pop(0))
        bad = BANNED & set(d)
        if bad or d.get("store") is not False or d.get("stream") is not True or not isinstance(d["input"], list) or any(i.get("role") == "system" for i in d["input"]):
            return self.out(400, {"error": {"code": "subscription_sharing_unsupported_capability", "param": str(bad), "message": "bad request"}})
        text = json.dumps(answer(d["text"]["format"]["schema"], d["input"][-1]["content"][0]["text"]), ensure_ascii=False)
        self.send_response(200); self.send_header("Content-Type", "text/event-stream"); self.send_header("Transfer-Encoding", "chunked"); self.end_headers()
        def ev(o): b = f"event: {o['type']}\ndata: {json.dumps(o)}\n\n".encode(); self.wfile.write(f"{len(b):x}\r\n".encode() + b + b"\r\n"); self.wfile.flush()
        ev({"type": "response.created"})
        for i in range(0, len(text), 9): ev({"type": "response.output_text.delta", "delta": text[i:i + 9]})
        ev({"type": "response.completed", "response": {}}); self.wfile.write(b"0\r\n\r\n")


def start():
    s = ThreadingHTTPServer(("127.0.0.1", 0), H); s.daemon_threads = True
    threading.Thread(target=s.serve_forever, daemon=True).start()
    return f"http://127.0.0.1:{s.server_address[1]}"
def sign_in(home):
    os.makedirs(home, exist_ok=True)
    with open(home + "/chatgpt.json", "w") as f: json.dump({"host_id": "urn:uuid:test", "client_id": "oaiapp_1", "subject": "user-1", "email": "test@example.com", "scopes": SCOPE.split(), "expires": time.time() + 3000, **{k: v for k, v in tokens("oaiapp_1").items() if k.endswith("token")}}, f)


if __name__ == "__main__":
    if len(sys.argv) > 1: sign_in(sys.argv[1])
    print(start(), flush=True); threading.Event().wait()
