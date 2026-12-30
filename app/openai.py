"""Talks to OpenAI with the user's own ChatGPT plan, through the official "Sign in with ChatGPT" for open-source apps.
https://learn.chatgpt.com/siwc/token-sharing-open-source  Standard library only."""
import base64, hashlib, hmac, http.client, json, os, re, secrets, ssl, tempfile, threading, time, uuid
from http.server import BaseHTTPRequestHandler, HTTPServer
from urllib.parse import parse_qs, urlencode, urlparse

NAME = "Anruf"
API = "https://api.openai.com/v1"
ISSUER = "https://auth.openai.com"
FAKE = os.environ.get("ANRUF_FAKE_OPENAI", "")  # tests only: a server on this Mac that plays OpenAI
if not re.fullmatch(r"http://127\.0\.0\.1:\d+", FAKE):
    FAKE = ""
PLAN = "chatgpt.tokens.use.direct"
SCOPES = f"openid profile email offline_access resource.invoke {PLAN}"
DEAD = {"invalid_grant", "invalid_refresh_token", "token_expired", "refresh_token_expired", "refresh_token_invalidated", "refresh_token_reused"}
AGAIN = "Bitte melde dich noch einmal mit ChatGPT an."
LIMIT = "Ein Limit deines ChatGPT-Plans ist erreicht."
SAY = {"subscription_sharing_user_not_eligible": "Dein ChatGPT-Plan kann in anderen Apps nicht benutzt werden.",
       "subscription_sharing_usage_limit_exceeded": LIMIT,
       "subscription_sharing_usage_unavailable": "ChatGPT ist gerade nicht erreichbar. Versuch es gleich noch einmal.",
       "subscription_sharing_user_unavailable": "ChatGPT ist gerade nicht erreichbar. Versuch es gleich noch einmal.",
       "subscription_sharing_invalid_user": AGAIN}


class OpenAIError(Exception):
    def __init__(self, text, code=""):
        super().__init__(text)
        self.code = code


def connect(url, timeout):
    u = urlparse(url)
    if FAKE:
        return http.client.HTTPConnection(urlparse(FAKE).netloc, timeout=timeout)
    cert = "/etc/ssl/cert.pem"  # macOS keeps its root certificates here; a downloaded Python doesn't know that
    return http.client.HTTPSConnection(u.netloc, timeout=timeout, context=ssl.create_default_context(cafile=cert if os.path.exists(cert) else None))


def fetch(url, form=None, token=None):
    """A small request: (status, JSON)."""
    c, u = connect(url, 30), urlparse(url)
    try:
        h = {"Authorization": f"Bearer {token}"} if token else {}
        if form is not None:
            h["Content-Type"] = "application/x-www-form-urlencoded"
        c.request("GET" if form is None else "POST", u.path, None if form is None else urlencode(form), h)
        r = c.getresponse()
        body = r.read()
        try:
            return r.status, json.loads(body or b"{}")
        except ValueError:
            return r.status, {}
    except (OSError, http.client.HTTPException):
        raise OpenAIError("Keine Verbindung zu OpenAI. Prüfe deine Internetverbindung.", "offline")
    finally:
        c.close()


def b64(s):
    return base64.urlsafe_b64decode(s + "=" * (-len(s) % 4))


def verify(jwt, keys, client, nonce, now=None):
    """Checks an ID token as OpenID Connect asks: RS256 signature, issuer, audience, expiry, nonce. Returns its claims."""
    try:
        head, body, sig = jwt.split(".")
        h, claims = json.loads(b64(head)), json.loads(b64(body))
        key = next(k for k in keys if k.get("kid") == h.get("kid") and k.get("kty") == "RSA")
        n, e = int.from_bytes(b64(key["n"])), int.from_bytes(b64(key["e"]))
        size, s = (n.bit_length() + 7) // 8, b64(sig)
        digest = bytes.fromhex("3031300d060960864801650304020105000420") + hashlib.sha256(f"{head}.{body}".encode()).digest()
        want = b"\x00\x01" + b"\xff" * (size - len(digest) - 3) + b"\x00" + digest
        aud = claims["aud"] if isinstance(claims["aud"], list) else [claims["aud"]]
        ok = (h["alg"] == "RS256" and size >= 256 and len(s) == size and hmac.compare_digest(pow(int.from_bytes(s), e, n).to_bytes(size), want)
              and claims["iss"] == ISSUER and client in aud and claims["exp"] > (now or time.time()) - 60 and hmac.compare_digest(claims["nonce"], nonce) and claims["sub"])
    except (ValueError, KeyError, TypeError, StopIteration, OverflowError):
        ok = False
    if not ok:
        raise OpenAIError("Die Anmeldung konnte nicht geprüft werden. Versuch es noch einmal.")
    return claims


PAGE = """<!doctype html><html lang="de"><meta charset="utf-8"><title>Anruf</title><style>body{font:17px -apple-system;display:grid;place-content:center;height:90vh;text-align:center;color-scheme:light dark}</style><h1>%s</h1><p>%s</p>"""


class Account:
    """The ChatGPT sign-in. Kept in one file on this Mac that only this user can read."""

    def __init__(self, home):
        self.path, self.l, self.wait, self.error = os.path.join(home, "chatgpt.json"), threading.RLock(), None, None
        try:
            with open(self.path) as f:
                self.d = json.load(f)
        except (OSError, ValueError):
            self.d = {}

    def save(self):
        fd, tmp = tempfile.mkstemp(dir=os.path.dirname(self.path))  # mkstemp makes it 0600
        with os.fdopen(fd, "w") as f:
            json.dump(self.d, f)
        os.replace(tmp, self.path)

    def status(self):
        on = bool(self.d.get("refresh_token"))
        return {"on": on, "plan": on and PLAN in self.d.get("scopes", []), "email": self.d.get("email", "") if on else "", "waiting": self.wait is not None, "error": self.error}

    # ---- signing in
    def login(self):
        """Starts a sign-in and returns the page to open in the browser."""
        with self.l:
            self.cancel()
            if not self.d.get("host_id"):  # stays the same on this Mac, also after signing out
                self.d["host_id"] = f"urn:uuid:{uuid.uuid4()}"
                self.save()
            state, nonce, verifier = (secrets.token_urlsafe(32) for _ in range(3))
            srv = HTTPServer(("127.0.0.1", 0), self._callback(state, nonce, verifier))
            self.wait = srv
            threading.Thread(target=srv.serve_forever, kwargs={"poll_interval": .2}, daemon=True).start()
            t = threading.Timer(600, lambda: self.cancel(srv))
            t.daemon = True
            t.start()
            known = self.d.get("client_id")
            q = {"client_id": known or "dynamic_agent_client", "ext_agent_host_id": self.d["host_id"], "response_type": "code",
                 "redirect_uri": f"http://127.0.0.1:{srv.server_address[1]}/auth/callback", "scope": SCOPES, "resource": API, "state": state, "nonce": nonce,
                 "code_challenge_method": "S256", "code_challenge": base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).decode().rstrip("=")}
            if not known:
                q["agent_name_hint"] = NAME
            elif self.d.get("id_token"):
                q["id_token_hint"] = self.d["id_token"]
            if known and self.d.get("refresh_token") and PLAN not in self.d.get("scopes", []):
                q["prompt"] = "consent"  # signed in before, but said no to using the plan
            return f"{FAKE or ISSUER}/api/accounts/authorize?{urlencode(q)}"

    def cancel(self, only=None):
        with self.l:
            srv = self.wait
            if srv is None or only not in (None, srv):
                return
            self.wait = self.error = None
        threading.Thread(target=lambda: (srv.shutdown(), srv.server_close()), daemon=True).start()

    def _callback(self, state, nonce, verifier):
        account = self

        class H(BaseHTTPRequestHandler):
            def log_message(self, *a):
                pass

            def do_GET(self):
                u = urlparse(self.path)
                q = {k: v[0] for k, v in parse_qs(u.query).items()}
                if u.path != "/auth/callback" or not hmac.compare_digest(q.get("state", ""), state) or account.wait is not self.server:
                    self.send_error(404)
                    return
                error = None
                try:
                    if q.get("iss", ISSUER) != ISSUER:
                        raise OpenAIError("Die Anmeldung konnte nicht geprüft werden. Versuch es noch einmal.")
                    if "error" in q or "code" not in q:
                        raise OpenAIError("Du hast die Anmeldung abgebrochen." if q.get("error") == "access_denied" else "Die Anmeldung hat nicht geklappt. Versuch es noch einmal.")
                    account.exchange(q, f"http://127.0.0.1:{self.server.server_address[1]}/auth/callback", nonce, verifier)
                except Exception as e:
                    error = str(e) if isinstance(e, OpenAIError) else "Die Anmeldung hat nicht geklappt. Versuch es noch einmal."
                b = (PAGE % (("Das hat nicht geklappt", error) if error else ("Fertig!", "Du kannst dieses Fenster schließen und zu Anruf zurückgehen."))).encode()
                self.send_response(200)
                self.send_header("Content-Type", "text/html; charset=utf-8")
                self.send_header("Content-Length", str(len(b)))
                self.end_headers()
                self.wfile.write(b)
                account.cancel(self.server)
                account.error = error
        return H

    def exchange(self, q, redirect, nonce, verifier):
        known = self.d.get("client_id")
        client = q.get("client_id") or known
        if not client or client == "dynamic_agent_client" or (known and client != known):
            raise OpenAIError("Die Anmeldung hat nicht geklappt. Versuch es noch einmal.")
        s, r = fetch(f"{ISSUER}/api/accounts/oauth/token", {"grant_type": "authorization_code", "client_id": client, "code": q["code"], "code_verifier": verifier, "redirect_uri": redirect, "resource": API})
        if s != 200 or not r.get("access_token") or not r.get("id_token"):
            raise OpenAIError("Die Anmeldung hat nicht geklappt. Versuch es noch einmal.")
        claims = verify(r["id_token"], fetch(f"{ISSUER}/.well-known/jwks.json")[1].get("keys", []), client, nonce)
        if known and self.d.get("subject") not in (None, claims["sub"]):
            raise OpenAIError("Das ist ein anderes ChatGPT-Konto. Entferne zuerst das alte Konto in den Einstellungen.")
        with self.l:
            self.d.update(client_id=client, subject=claims["sub"], email=claims.get("email", ""), id_token=r["id_token"])
            self._keep(r)

    def _keep(self, r):
        self.d.update(access_token=r["access_token"], expires=time.time() + r.get("expires_in", 3600))
        self.d["refresh_token"] = r.get("refresh_token") or self.d.get("refresh_token")
        if r.get("id_token"):
            self.d["id_token"] = r["id_token"]
        if "scope" in r:
            self.d["scopes"] = r["scope"].split()
        self.save()

    # ---- using it
    def token(self, fresh=False):
        with self.l:  # one refresh at a time: every refresh token works only once
            if not self.d.get("refresh_token"):
                raise OpenAIError("Melde dich zuerst mit ChatGPT an.", "signed_out")
            if PLAN not in self.d.get("scopes", []):
                raise OpenAIError("Anruf darf deinen ChatGPT-Plan noch nicht benutzen. Erlaube es in den Einstellungen.", "no_plan")
            if fresh or self.d.get("expires", 0) < time.time() + 300:
                s, r = fetch(f"{ISSUER}/api/accounts/oauth/token", {"grant_type": "refresh_token", "client_id": self.d["client_id"], "refresh_token": self.d["refresh_token"], "resource": API})
                e = r.get("error")
                code = (e.get("code") or e.get("type") or "") if isinstance(e, dict) else e or ""
                if code in DEAD:
                    self._clear()
                    raise OpenAIError(AGAIN, "signed_out")
                if s != 200 or not r.get("access_token"):
                    raise OpenAIError("ChatGPT ist gerade nicht erreichbar. Versuch es gleich noch einmal.")
                self._keep(r)
            return self.d["access_token"]

    def _clear(self):
        for k in ("access_token", "refresh_token", "id_token", "expires", "scopes"):
            self.d.pop(k, None)
        self.save()

    def logout(self, forget=False):
        """Ends the sign-in at OpenAI and here. True if OpenAI confirmed it."""
        with self.l:
            self.cancel()
            done, t = True, self.d.get("refresh_token")
            if t:
                try:
                    done = fetch(f"{ISSUER}/api/accounts/oauth/revoke", {"token": t, "token_type_hint": "refresh_token", "client_id": self.d["client_id"]})[0] == 200
                except OpenAIError:
                    done = False
            self._clear()
            if forget:  # so another ChatGPT account can sign in
                self.d = {"host_id": self.d["host_id"]} if self.d.get("host_id") else {}
                self.save()
            return done

    def models(self):
        s, r = fetch(f"{API}/models", token=self.token())
        return [{"id": m["slug"], "name": m.get("display_name") or m["slug"]} for m in r.get("models", []) if m.get("visibility") == "list"] if s == 200 else []


def partial_reply(buf):
    """The finished `reply` string from JSON that is still streaming in, else None."""
    m = re.match(r'\s*\{\s*"reply"\s*:\s*("(?:[^"\\]|\\.)*")', buf, re.S)
    return json.loads(m.group(1)) if m else None


def events(r):
    """Server-sent events, as JSON."""
    data = []
    for line in r:
        line = line.decode().rstrip("\r\n")
        if line.startswith("data:"):
            data.append(line[5:].lstrip())
        elif not line and data:
            s, data = "\n".join(data), []
            if s != "[DONE]":
                yield json.loads(s)


class Chat:
    """One conversation. OpenAI stores nothing (`store: false`), so every turn sends what was said so far."""

    def __init__(self, account, instructions, model):
        self.account, self.instructions, self.model, self.said = account, instructions, model, []
        self.l, self.c, self.closed = threading.Lock(), None, False

    def turn(self, text, schema, on_reply=None, timeout=60):
        with self.l:
            ask = {"type": "message", "role": "user", "content": [{"type": "input_text", "text": text}]}
            for attempt in range(3):
                try:
                    out = self._send(ask, schema, on_reply, timeout)
                    break
                except OpenAIError as e:
                    if attempt == 2 or self.closed:
                        raise
                    if e.code == "stale":  # the kept connection had been closed meanwhile
                        continue
                    if e.code == "expired":
                        self.account.token(fresh=True)
                    elif e.code == "model":
                        have = [m["id"] for m in self.account.models() if m["id"] != self.model]
                        if not have:
                            raise
                        self.model = have[0]
                    else:
                        raise
            try:
                d = json.loads(out)
            except ValueError:
                raise OpenAIError("Karls Antwort war nicht lesbar. Versuch es noch einmal.")
            self.said += [ask, {"type": "message", "role": "assistant", "content": [{"type": "output_text", "text": out}]}]
            return d

    def _send(self, ask, schema, on_reply, timeout):
        body = json.dumps({"model": self.model, "instructions": self.instructions, "input": [*self.said, ask], "store": False, "stream": True, "reasoning": {"effort": "low"},
                           "text": {"format": {"type": "json_schema", "name": "answer", "strict": True, "schema": schema}}})
        head = {"Authorization": f"Bearer {self.account.token()}", "Content-Type": "application/json", "Accept": "text/event-stream"}
        kept, end = self.c is not None, time.time() + timeout
        if not kept:
            self.c = connect(API, timeout)
        try:
            self.c.request("POST", urlparse(API).path + "/responses", body, head)
            r = self.c.getresponse()
        except (OSError, http.client.HTTPException, AttributeError):
            self._drop()
            raise OpenAIError("Keine Verbindung zu OpenAI. Prüfe deine Internetverbindung.", "stale" if kept else "offline")
        try:
            if r.status != 200:
                try:
                    d = json.loads(r.read())
                except ValueError:
                    d = {}
                raise self._error(r.status, d.get("error") if isinstance(d.get("error"), dict) else {"message": str(d.get("detail", ""))})
            buf, told = "", False
            for e in events(r):
                k = e.get("type")
                if time.time() > end:
                    break
                if k == "response.output_text.delta":
                    buf += e["delta"]
                    if on_reply and not told and (say := partial_reply(buf)) is not None:
                        told = True
                        on_reply(say)
                elif k == "response.completed":
                    r.read()  # so the connection can be used again
                    if on_reply and not told:
                        on_reply(json.loads(buf)["reply"])
                    return buf
                elif k in ("response.failed", "response.incomplete", "error"):
                    x = (e.get("response") or {}).get("error") or e.get("error") or e
                    err = self._error(500, x if isinstance(x, dict) else {})
                    raise OpenAIError(str(err), "" if told else err.code)
            raise OpenAIError("Karl hat zu lange nicht geantwortet. Versuch es noch einmal.")
        except (OSError, http.client.HTTPException, ValueError, KeyError, AttributeError):
            self._drop()
            raise OpenAIError("Die Verbindung zu OpenAI ist abgebrochen. Versuch es noch einmal.")
        except OpenAIError:
            self._drop()
            raise

    def _error(self, status, e):
        code, text = str(e.get("code") or ""), str(e.get("message") or "")
        if code in SAY:
            return OpenAIError(SAY[code], "expired" if code == "subscription_sharing_invalid_user" else code)
        if status == 401:
            return OpenAIError(AGAIN, "expired")
        if code == "model_not_found" or (code == "subscription_sharing_unsupported_capability" and e.get("param") == "model"):
            return OpenAIError("Dieses Modell gibt es in deinem ChatGPT-Plan nicht.", "model")
        if status == 429:
            return OpenAIError("Gerade sind es zu viele Anfragen. Versuch es in einer Minute noch einmal.", code)  # too fast, the plan is not used up
        return OpenAIError("OpenAI meldet: " + (text or f"Fehler {status}")[:300], code)

    def _drop(self):
        c, self.c = self.c, None
        if c:
            c.close()

    def close(self):
        self.closed = True
        self._drop()
