"""ChatGPT data, only via your own import, and a filter for secrets."""
import io, json, re, zipfile

SECRET = re.compile(r"(sk-[\w-]{12,}|gh[pousr]_\w{16,}|xox\w-[\w-]{10,}|AKIA\w{16}|eyJ[\w-]{20,}[\w.-]*"
                    r"|(?i:password|passwort|api[_ -]?key|token|secret)\s*[:=]\s*\S+)")


def scrub(s):
    return SECRET.sub("[entfernt]", s)


def parse_chatgpt(data, limit=60):
    """An export .zip, a conversations.json, or plain text copied from ChatGPT."""
    blobs = []
    if data[:2] == b"PK":
        with zipfile.ZipFile(io.BytesIO(data)) as z:
            for i in z.infolist():
                if re.search(r"(^|/)conversations[^/]*\.json$", i.filename):
                    if i.file_size > 600_000_000:
                        raise ValueError("Dieser Export ist zu groß.")
                    blobs.append(z.read(i))
        if not blobs:
            raise ValueError("In dieser Zip-Datei sind keine Gespräche. Nimm den Export, den ChatGPT dir per E-Mail schickt.")
    elif data.lstrip()[:1] in (b"[", b"{"):
        blobs.append(data)
    else:
        text = data.decode("utf-8", "strict").strip()
        if not text:
            raise ValueError("Diese Datei ist leer.")
        return {"text": scrub(text)[:6000], "titles": []}
    rows = []
    for b in blobs:
        d = json.loads(b)
        for c in d if isinstance(d, list) else d.get("conversations", []):
            if isinstance(c, dict) and c.get("title"):
                rows.append((float(c.get("update_time") or c.get("create_time") or 0), scrub(str(c["title"]))[:100]))
    if not rows:
        raise ValueError("In dieser Datei sind keine Gespräche.")
    return {"text": "", "titles": [t for _, t in sorted(rows, reverse=True)[:limit]]}
