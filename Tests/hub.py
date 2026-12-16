"""A stand-in for the Hugging Face API: two small shards and a vision file, served whole or by ranges. Prints its address."""
import hashlib, http.server, json

SHARDS = {f"Q4/m-0000{i}-of-00002.gguf": str(i).encode() * 3_000_000 for i in (1, 2)}
SHARDS["mmproj-BF16.gguf"] = b"v" * 1_000_000

class Hub(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        code = 200
        if self.path.endswith("/revision/main"):
            body = json.dumps({"sha": "abc123"}).encode()
        elif "/tree/" in self.path:
            body = json.dumps([{"path": p, "size": len(d), "lfs": {"oid": hashlib.sha256(d).hexdigest()}} for p, d in SHARDS.items()
                               if "recursive" in self.path or p.startswith("Q4/") == self.path.endswith("/Q4")]).encode()
        else:
            body = SHARDS[self.path.split("/resolve/abc123/")[1]]
            if r := self.headers.get("Range"):
                first, last = map(int, r[6:].split("-"))
                code, body = 206, body[first:last + 1]
        self.send_response(code)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
    def log_message(self, *a): print(self.path, self.headers.get("Range"), flush=True)

server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Hub)
print(f"http://127.0.0.1:{server.server_port}", flush=True)
server.serve_forever()
