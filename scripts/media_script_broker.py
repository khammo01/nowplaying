#!/usr/bin/env python3
"""Private, collector-owned socket; serialize scripts into one reusable OSA host.

No network listeners, credentials or script data in logs. A hung helper is
terminated and reaped before a new one can start. Clients have hard deadlines.
"""
import json
import os
from pathlib import Path
import select
import signal
import socket
import subprocess
import sys
import time

LIMIT = 4 * 1024 * 1024
HELPER = Path(__file__).with_name("media_script_worker.js")

def read_request(conn):
    data = bytearray()
    while True:
        chunk = conn.recv(65536)
        if not chunk:
            return json.loads(data)
        data.extend(chunk)
        if len(data) > LIMIT:
            raise ValueError("request too large")

class Worker:
    def __init__(self, command=None):
        self.command = command or ["/usr/bin/osascript", "-l", "JavaScript", str(HELPER)]
        self.proc = None
        self.retry_at = 0.0
        self.buffer = bytearray()
        self.calls = 0
        self.starts = 0
        self.errors = 0
        self.timeouts = 0
        self.transport_failures = 0

    def stop(self):
        if self.proc is not None:
            if self.proc.poll() is None:
                self.proc.kill()
            self.proc.wait()
            self.proc.stdin.close()
            self.proc.stdout.close()
            self.proc = None
        self.buffer.clear()

    def call(self, source, deadline):
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            return {"status":124}
        if time.monotonic() < self.retry_at:
            return {"status":75}
        try:
            if self.proc is None or self.proc.poll() is not None:
                self.stop()
                self.proc = subprocess.Popen(self.command, stdin=subprocess.PIPE,
                                             stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
                self.starts += 1
            wire = (json.dumps({"source":source}, ensure_ascii=True) + "\n").encode()
            # A request may be larger than a pipe buffer: bound writing too.
            fd = self.proc.stdin.fileno()
            os.set_blocking(fd, False)
            while wire:
                remaining = deadline - time.monotonic()
                if remaining <= 0 or not select.select([], [fd], [], remaining)[1]:
                    raise TimeoutError()
                try:
                    n = os.write(fd, wire)
                    wire = wire[n:]
                except BlockingIOError:
                    continue
            fd = self.proc.stdout.fileno()
            while b"\n" not in self.buffer:
                remaining = deadline - time.monotonic()
                if remaining <= 0 or not select.select([fd], [], [], remaining)[0]:
                    raise TimeoutError()
                chunk = os.read(fd, 65536)
                if not chunk:
                    raise OSError("worker exited")
                self.buffer.extend(chunk)
                if len(self.buffer) > LIMIT:
                    raise ValueError("reply too large")
            line, tail = self.buffer.split(b"\n", 1)
            self.buffer = bytearray(tail)
            reply = json.loads(line)
            self.calls += 1
            if not reply.get("ok"):
                self.errors += 1
                return {"status":1}
            return {"status":0, "result":reply.get("result","")}
        except TimeoutError:
            self.timeouts += 1
            self.stop()
            self.retry_at = time.monotonic() + 15
            return {"status":124}
        except (OSError, ValueError, TypeError, KeyError):
            self.transport_failures += 1
            self.stop()
            self.retry_at = time.monotonic() + 30
            return {"status":75}

def serve(path):
    owner = os.getppid()
    worker = Worker()
    listener = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    def terminate(*_):
        raise SystemExit(0)
    signal.signal(signal.SIGTERM, terminate)
    signal.signal(signal.SIGINT, terminate)
    try:
        listener.bind(path)
        os.chmod(path, 0o600)
        listener.listen(4)
        listener.settimeout(1)
        while os.getppid() == owner:
            try:
                conn, _ = listener.accept()
            except socket.timeout:
                continue
            with conn:
                conn.settimeout(2)
                try:
                    req = read_request(conn)
                    if req.get("stats") is True:
                        reply = {"status":0,"result":json.dumps({"worker_pid":worker.proc.pid if worker.proc else None,
                                    "calls":worker.calls,"starts":worker.starts,"script_errors":worker.errors,
                                    "timeouts":worker.timeouts,"transport_failures":worker.transport_failures})}
                    else:
                        # Python 3.9 on macOS uses a per-process monotonic origin;
                        # newer Python uses a system-wide origin. Do not send an
                        # absolute monotonic timestamp between interpreters.
                        # Convert the shared wall deadline to this process's
                        # monotonic clock, accounting for time in the queue.
                        remaining = max(0.0, min(20.0, float(req["deadline_epoch"]) - time.time()))
                        deadline = time.monotonic() + remaining
                        reply = worker.call(req["source"], deadline)
                    conn.sendall(json.dumps(reply).encode())
                except (OSError, ValueError, TypeError, KeyError):
                    pass
    finally:
        worker.stop()
        listener.close()
        try:
            os.unlink(path)
        except OSError:
            pass

def client(path, seconds, args):
    try:
        if args == ["--stats"]:
            req = {"stats":True}
        else:
            if not args:
                source = sys.stdin.read()
            elif len(args)==2 and args[0]=="-e":
                source = args[1]
            elif len(args)==1:
                source = Path(args[0]).read_text(encoding="utf-8")
            else:
                return 75
            req = {"source":source,"deadline_epoch":time.time()+seconds}
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as conn:
            conn.settimeout(seconds+0.5)
            conn.connect(path)
            conn.sendall(json.dumps(req).encode())
            conn.shutdown(socket.SHUT_WR)
            response = read_request(conn)
        if response.get("status")==0:
            print(response.get("result",""))
        return int(response["status"])
    except socket.timeout:
        return 124
    except (OSError, ValueError, TypeError, KeyError):
        return 75

if __name__ == "__main__":
    if len(sys.argv)==3 and sys.argv[1]=="serve":
        serve(sys.argv[2])
    elif len(sys.argv)>=4 and sys.argv[1] in ("call", "call-fallback"):
        args = sys.argv[4:]
        # Save stdin source before trying the socket so fallback can replay it.
        if not args:
            args = ["-e", sys.stdin.read()]
        status = client(sys.argv[2], float(sys.argv[3]), args)
        if status == 75 and sys.argv[1] == "call-fallback":
            os.execv("/usr/bin/perl", ["perl", "-e",
                "alarm(shift); exec {$ARGV[0]} @ARGV or die $!;",
                str(max(1,int(float(sys.argv[3])))), "/usr/bin/osascript", *args])
        raise SystemExit(status)
    else:
        raise SystemExit(64)
