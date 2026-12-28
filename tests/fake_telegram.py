"""Local stand-in for the Telegram API, for tests. Prints every message it gets."""
import http.server, json, sys, time
class H(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        print("GOT", self.path.split("/")[1], body["chat_id"], body["text"], flush=True)
        if self.path.startswith("/hang"): time.sleep(20)
        self.send_response(401 if self.path.startswith("/deny") else 200); self.end_headers(); self.wfile.write(b"{}")
    def log_message(self, *a): pass
http.server.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
