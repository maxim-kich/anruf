"""Sign-in, token renewal and the conversation, against fake_openai.py. No internet, no account."""
import json, os, sys, tempfile, time, unittest, urllib.request
sys.path[:0] = [os.path.dirname(__file__), os.path.join(os.path.dirname(__file__), "../app")]
import fake_openai as fake
os.environ["ANRUF_FAKE_OPENAI"] = fake.start()
import openai, server
S = fake.S


class T(unittest.TestCase):
    def setUp(self):
        self.h = tempfile.mkdtemp(); S.update(fail=[], log=[], scope=fake.SCOPE, deny=False, sub="user-1"); self.a = openai.Account(self.h)
    def browse(self, url): return urllib.request.urlopen(url).read().decode()
    def login(self): p = self.browse(self.a.login()); time.sleep(.05); return p
    def chat(self): fake.sign_in(self.h); self.a = openai.Account(self.h); return openai.Chat(self.a, "Du bist Karl.", "gpt-6.1-sol")

    def test_sign_in(self):
        with self.assertRaises(openai.OpenAIError): self.a.token()
        self.assertIn("Fertig", self.login()); s = self.a.status()
        self.assertEqual((s["on"], s["plan"], s["email"], s["waiting"], s["error"]), (True, True, "test@example.com", False, None))
        self.assertEqual(os.stat(self.a.path).st_mode & 0o777, 0o600); self.assertTrue(self.a.token().startswith("at-"))
        self.assertEqual(openai.Account(self.h).status()["on"], True); host = self.a.d["host_id"]
        self.assertTrue(self.a.logout()); self.assertFalse(self.a.status()["on"]); self.login()
        self.assertEqual((S["log"][-1]["client_id"], S["log"][-1]["ext_agent_host_id"]), ("oaiapp_1", host))  # same Mac, same registration

    def test_sign_in_refused(self):
        S["deny"] = True; self.assertIn("abgebrochen", self.login()); self.assertIn("abgebrochen", self.a.status()["error"]); self.assertFalse(self.a.status()["on"])
        S.update(deny=False, scope="openid email offline_access"); self.login(); self.assertEqual((self.a.status()["on"], self.a.status()["plan"]), (True, False))
        with self.assertRaises(openai.OpenAIError): self.a.token()

    def test_other_account_refused(self):
        self.login(); S["sub"] = "user-2"; self.assertIn("anderes ChatGPT-Konto", self.login()); self.assertEqual(self.a.d["subject"], "user-1")

    def test_wrong_state_ignored(self):
        url = self.a.login(); port = self.a.wait.server_address[1]
        with self.assertRaises(urllib.error.HTTPError): self.browse(f"http://127.0.0.1:{port}/auth/callback?code=x&state=wrong")
        self.assertTrue(self.a.status()["waiting"]); self.assertIn("Fertig", self.browse(url))

    def test_id_token_checks(self):
        c = {"iss": openai.ISSUER, "aud": "me", "sub": "u", "nonce": "n", "exp": time.time() + 99}; ok = fake.jwt(c)
        self.assertEqual(openai.verify(ok, [fake.JWK], "me", "n")["sub"], "u"); h, b, s = ok.split(".")
        bad = [f"{h}.{fake.enc(json.dumps({**c, 'sub': 'x'}).encode())}.{s}", f"{h}.{b}.{fake.enc(b'0' * 256)}", f"{fake.enc(b'{}')}.{b}.{s}", "x"] + [fake.jwt({**c, **k}) for k in ({"iss": "https://evil"}, {"aud": "you"}, {"exp": 1}, {"nonce": "m"})]
        for t in bad:
            with self.assertRaises(openai.OpenAIError): openai.verify(t, [fake.JWK], "me", "n")

    def test_talk(self):
        c, said = self.chat(), []; d = c.turn("Ich habe gegangen.", server.REPLY, said.append)
        self.assertEqual(said, [d["reply"]]); self.assertEqual(len(d["corrections"]), 1); c.turn("Gut.", server.REPLY)
        self.assertEqual([i["role"] for i in S["log"][-1]["input"]], ["user", "assistant", "user"])  # the whole talk goes along

    def test_renewal(self):
        c = self.chat(); old = self.a.d["refresh_token"]; self.a.d["expires"] = 0; c.turn("Hallo", server.REPLY); self.assertNotEqual(self.a.d["refresh_token"], old)
        S["access"].clear(); c.turn("Hallo", server.REPLY)  # refused although it looked valid: renew and go on
        S["refresh"].clear(); self.a.d["expires"] = 0
        with self.assertRaisesRegex(openai.OpenAIError, "noch einmal mit ChatGPT"): c.turn("Hallo", server.REPLY)
        self.assertFalse(self.a.status()["on"])

    def test_errors(self):
        c = self.chat(); S["fail"] = [(429, {"error": {"code": "rate_limit_exceeded"}})]
        with self.assertRaisesRegex(openai.OpenAIError, "zu viele Anfragen"): c.turn("Hallo", server.REPLY)
        c = self.chat(); S["fail"] = [(429, {"error": {"code": "subscription_sharing_usage_limit_exceeded"}})]
        with self.assertRaisesRegex(openai.OpenAIError, "Limit"): c.turn("Hallo", server.REPLY)
        self.assertEqual(c.said, []); c.model = "gone"; S["fail"] = [(404, {"error": {"code": "model_not_found"}})]; c.turn("Hallo", server.REPLY); self.assertEqual(c.model, "gpt-6.1-sol")
        S["fail"] = [(503, {"detail": "down"})]
        with self.assertRaisesRegex(openai.OpenAIError, "OpenAI meldet"): c.turn("Hallo", server.REPLY)
        c.turn("Hallo", server.REPLY); c.c.sock.close(); c.turn("Hallo", server.REPLY)  # a dropped connection is opened again


unittest.main()
