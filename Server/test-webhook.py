"""Exercise compiled binaries on loopback with generated credentials and isolated data only."""
import concurrent.futures
import json
import os
from pathlib import Path
import secrets
import socket
import subprocess
import sys
import tempfile
import time
from urllib.error import HTTPError
from urllib.request import Request, build_opener, ProxyHandler

if not __debug__:
    raise SystemExit("Assertions required")
root = Path(__file__).resolve().parent
binary = Path(sys.argv[1]).resolve()
old = Path(sys.argv[2]).resolve() if len(sys.argv) > 2 else None
inputs = [json.loads((root / "Examples" / ("Zapier-" + key + ".json")).read_text())
          for key in ("task", "context")]

def run(folder):
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        addr = "127.0.0.1:" + str(sock.getsockname()[1])
    tokens = [secrets.token_hex(32) for _ in range(4)]
    mcp, plaud, tg, hook = tokens
    cfg = dict(BC_PROJECT="personal", BC_ADDR=addr, BC_DATA=folder, BC_TOKEN=mcp,
               BC_PLAUD_TOKEN=plaud, BC_CHAT_ID="-100", BC_USER_ID="17",
               BC_TELEGRAM_SECRET=tg, BC_WEBHOOK_TOKEN=hook, BC_WEBHOOK_PROJECTS="second")
    server = None
    def post(path, token, obj, code=200):
        auth = ({"X-Telegram-Bot-Api-Secret-Token": token} if path == "/telegram"
                else {"Authorization": "Bearer " + token})
        req = Request("http://" + addr + path, json.dumps(obj, ensure_ascii=False).encode(),
                      {"Content-Type": "application/json", **auth})
        try:
            resp = build_opener(ProxyHandler({})).open(req, timeout=6)
        except HTTPError as err:
            resp = err
        with resp:
            body = resp.read()
            assert resp.status == code, (path, resp.status, code)
            assert all(t.encode() not in body for t in tokens)
            return json.loads(body) if body else None

    def start(app):
        nonlocal server
        if server:
            server.terminate()
            server.wait(timeout=5)
        server = subprocess.Popen([str(app)], cwd=folder, env=cfg,
                                  stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        for _ in range(60):
            assert server.poll() is None
            if subprocess.run([str(app), "health"], env=cfg, cwd=folder).returncode == 0:
                return
            time.sleep(.06)
        raise RuntimeError("loopback did not become healthy")

    def rpc(tool, **fields):
        response = post("/mcp", mcp, {"jsonrpc":"2.0","method":"tools/call","id":1,
                                     "params":{"name":tool, "arguments":fields}})
        result = response["result"]
        assert json.loads(result["content"][0]["text"]) == result["structuredContent"]
        return result["structuredContent"]

    try:
        start(old or binary)
        rpc("bc_submit", ref="initial", goal="Manual review")
        post("/telegram", tg, {"update_id":32,"message":{"message_id":12,"chat":{"id":-100},
                                                     "from":{"id":17},"text":"/task Ticket"}})
        post("/plaud", plaud, {"recording_id":"demo", "tasks":["Read minutes"]})
        assert len(rpc("bc_tasks", after=0)["tasks"]) == 3
        if old:
            start(binary)
        legacy = Path(folder, "inbox.json").read_bytes()
        for token in ["wrong", mcp, tg, plaud]:
            post("/webhook", token, inputs[0], 401)
        post("/mcp", hook, {}, 401)
        post("/webhook", hook, {}, 422)
        post("/webhook", hook, dict(inputs[0], project="other"), 422)
        for i, event in enumerate(inputs,1):
            assert post("/webhook", hook, event, 201) == {"id":i, "accepted":True, "duplicate":False}
        with concurrent.futures.ThreadPoolExecutor(max_workers=10) as pool:
            copies = pool.map(lambda i: post("/webhook", hook, inputs[i%2]), range(60))
            assert all(result["id"]==i%2+1 and result["duplicate"] for i,result in enumerate(copies))
        post("/webhook",hook,dict(inputs[0],action="context"),409)
        post("/webhook",hook,dict(inputs[1],project="second"),201)
        assert Path(folder,"inbox.json").read_bytes()==legacy
        if old:
            start(old)
            assert len(rpc("bc_tasks")["tasks"])==3
            assert rpc("bc_submit",ref="rollback",goal="Manual")["ids"] == [4]
        start(binary)
        for i,event in enumerate(inputs,1):
            assert post("/webhook",hook,event) == {"id":i, "accepted":True, "duplicate":True}
        events = rpc("bc_webhooks",project="personal",after=0)["events"]
        assert len(events)==2
        for i,event in enumerate(events):
            assert event["id"]==i+1 and event["source"]=="webhook" and event["created"]
            for key in ["event_id","action","text","title"]:
                assert event.get(key)==inputs[i].get(key)
        assert rpc("bc_webhooks",project="personal",after=1)["events"]==events[1:]
        assert rpc("bc_webhooks",project="personal",after=2)["events"]==[]
        second=rpc("bc_webhooks",project="second",after=0)
        assert second["project"]=="second" and len(second["events"])==1
        assert len(rpc("bc_tasks")["tasks"])==3+int(old is not None)
        assert all(t.encode() not in path.read_bytes() for t in tokens
                   for path in Path(folder).rglob("*") if path.is_file())
        print("PASS POST and MCP, retries, restart, two projects, legacy routes, rollback:", bool(old))
    finally:
        if server and server.poll() is None:
            server.terminate()
            server.wait(timeout=5)

with tempfile.TemporaryDirectory() as folder:
    run(folder)
