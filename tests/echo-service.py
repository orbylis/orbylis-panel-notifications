#!/usr/bin/python3 -I
"""A stand-in for the model service. usage: echo-service.py SOCKET STATEDIR

Two chat models, "big" on the graphics card and "tiny" on the neural processor; STATEDIR/installed, when there, lists which
are installed. Each chat request is added to STATEDIR/requests.json (one line each). The answer is a list in the form the
panel asks for: "[n] <title>" for the first blocks, after a short reasoning block as a model that thinks would write."""
import http.server, json, os, re, socketserver, sys, time

state = sys.argv[2]

def installed():
    try:
        return open(os.path.join(state, "installed")).read().split()
    except FileNotFoundError:
        return ["big", "tiny"]

class H(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def address_string(self): return "unix"
    def log_message(self, *a): pass
    def send_json(self, obj):
        d = json.dumps(obj).encode()
        self.send_response(200); self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(d))); self.end_headers(); self.wfile.write(d)
    def do_GET(self):
        if self.path == "/orbylis/v1/status": self.send_json({"enabled": True})
        elif self.path == "/v1/models": self.send_json({"data": [{"id": i} for i in installed()]})
        elif self.path == "/orbylis/v1/catalog": self.send_json({"models": [
            {"id": "big", "name": "Big", "kind": "chat", "fit": {"placement": "gpu"}},
            {"id": "tiny", "name": "Tiny", "kind": "chat", "fit": {"placement": "npu"}}]})
        else: self.send_response(404); self.send_header("Content-Length", "0"); self.end_headers()
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        with open(os.path.join(state, "requests.json"), "a") as f:
            f.write(json.dumps(body) + "\n")
        text = body["messages"][-1]["content"]
        blocks = re.findall(r"^\[(\d+)\] app: .*?^title: (.*?)$", text, re.M | re.S)
        if blocks:
            lines = ["[%s] %s" % b for b in blocks[:4]] + ["[0] The rest can wait."]
        else:  # the combine request: keep the first lines
            lines = text.strip().split("\n")[:4]
        time.sleep(0.3)
        self.send_response(200); self.send_header("Content-Type", "text/event-stream"); self.send_header("Transfer-Encoding", "chunked"); self.end_headers()
        def chunk(s):
            b = s.encode(); self.wfile.write(b"%x\r\n" % len(b) + b + b"\r\n"); self.wfile.flush()
        for w in ["<think>\nhm\n</think>\n\n"] + [l + "\n" for l in lines]:
            chunk("data: " + json.dumps({"choices": [{"delta": {"content": w}}]}) + "\n\n")
        chunk("data: [DONE]\n\n"); self.wfile.write(b"0\r\n\r\n")

sock = sys.argv[1]
if os.path.exists(sock): os.unlink(sock)
class S(socketserver.ThreadingMixIn, socketserver.UnixStreamServer): daemon_threads = True
S(sock, H).serve_forever()
