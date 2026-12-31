# Drives Uptime Kuma for tests/vm/services.nix and recovery.nix: `setup`
# creates the first administrator and two monitors, `check` logs in and reads
# them back.
import sys
import threading
import time

import socketio

url, command = sys.argv[1:]
login = {"username": "admin", "password": "correct-horse-battery", "token": ""}
monitors = {}

sio = socketio.Client()
sio.on("monitorList", monitors.update)
# The server drops what arrives before its handlers are there; it asks for the
# login once they are.
ready = threading.Event()
sio.on("loginRequired", ready.set)
sio.connect(url, wait_timeout=30)
assert ready.wait(30)


def call(event, *args):
    return sio.call(event, args, timeout=30)


def ok(event, *args):
    answer = call(event, *args)
    assert answer["ok"], (event, answer)
    return answer


if command == "setup":
    assert call("needSetup") is True
    ok("setup", login["username"], login["password"])
ok("login", login)

if command == "setup":
    for kind, target in (
        ("http", {"url": url}),
        ("ping", {"hostname": "127.0.0.1"}),
    ):
        ok("add", {
            "type": kind,
            "name": kind,
            "interval": 20,
            "retryInterval": 20,
            "maxretries": 0,
            "timeout": 10,
            "accepted_statuscodes": ["200-299"],
            "notificationIDList": {},
            "conditions": [],
            **target,
        })

# A monitor added here is not in the list sent at login.
ok("getMonitorList")
for _ in range(60):
    if len(monitors) == 2:
        break
    time.sleep(1)
names = sorted(m["name"] for m in monitors.values())
assert names == ["http", "ping"], monitors


def beats(monitor):
    return ok("getMonitorBeats", monitor["id"], 1)["data"]


for monitor in monitors.values():
    for _ in range(60):
        if beats(monitor):
            break
        time.sleep(1)
    last = beats(monitor)[-1]
    assert last["status"] == 1, (monitor["name"], last)

sio.disconnect()
