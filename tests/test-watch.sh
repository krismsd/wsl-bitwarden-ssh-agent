#!/usr/bin/env bash
# Exercise bitwarden-agent-watch against a fake agent, with the toast helper stubbed
# out to log its calls. Needs socat and python3; no Bitwarden or Windows involved.
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
t=$(mktemp -d)
trap 'kill $(jobs -p) 2>/dev/null || true; rm -rf "$t"' EXIT

# The watcher runs the toast helper that sits next to it, so put a stub there.
cp "$repo/bin/bitwarden-agent-watch" "$t/"
printf '#!/bin/sh\necho "$*" >> "%s/toasts.log"\n' "$t" > "$t/bitwarden-agent-toast"
chmod +x "$t/bitwarden-agent-toast"

cat > "$t/fake_agent.py" <<'EOF'
import os, struct, sys, time
mode = sys.argv[1]; s = lambda b: struct.pack(">I", len(b)) + b
buf = b""
while d := os.read(0, 65536):
    buf += d
    while len(buf) >= 4 and len(buf) >= 4 + struct.unpack(">I", buf[:4])[0]:
        n = struct.unpack(">I", buf[:4])[0]; kind = buf[4]; buf = buf[4 + n:]
        if kind == 11:
            if mode.startswith("slowlist"):
                time.sleep(2)
            resp = bytes([12]) + struct.pack(">I", 1) + s(b"fake-key-blob") + s(b"test key")
        elif mode == "slow":
            time.sleep(2); resp = bytes([14]) + s(b"sig")
        elif mode.endswith("fail"):
            resp = bytes([5])
        else:
            resp = bytes([14]) + s(b"sig")
        os.write(1, struct.pack(">I", len(resp)) + resp)
EOF

cat > "$t/client.py" <<'EOF'
import socket, struct, sys
s = socket.socket(socket.AF_UNIX); s.connect(sys.argv[1]); st = lambda b: struct.pack(">I", len(b)) + b
def req(kind, body=b""):
    m = bytes([kind]) + body; s.sendall(struct.pack(">I", len(m)) + m)
    n = struct.unpack(">I", s.recv(4))[0]; r = b""
    while len(r) < n: r += s.recv(n - len(r))
    return r[0]
print(req(11), req(13, st(b"fake-key-blob") + st(b"data") + b"\0\0\0\0"))
EOF

# run MODE COOLDOWN EXPECTED_SIGN_REPLY
run() {
  local sock=$t/$1.sock
  XDG_RUNTIME_DIR=$t BW_AGENT_NOTIFY_AFTER=1 BW_AGENT_NOTIFY_COOLDOWN=$2 \
    socat UNIX-LISTEN:"$sock",fork EXEC:"$t/bitwarden-agent-watch python3 $t/fake_agent.py $1",nofork 2>/dev/null &
  local pid=$!
  for _ in $(seq 50); do [[ -S $sock ]] && break; sleep 0.1; done
  local got; got=$(python3 "$t/client.py" "$sock")
  [[ $got == "12 $3" ]] || { echo "FAIL: $1 replied '$got', expected '12 $3'"; exit 1; }
  sleep 0.3; kill "$pid"; wait "$pid" 2>/dev/null || true
}

# expect NAME LINE...   compare the toast log, then reset it
expect() {
  local name=$1; shift
  local want; want=$(printf '%s\n' "$@")
  local got; got=$(cat "$t/toasts.log" 2>/dev/null || true)
  if [[ $got == "$want" ]]; then echo "ok   $name"; else
    printf 'FAIL %s\n  want: %s\n  got:  %s\n' "$name" "${want//$'\n'/ | }" "${got//$'\n'/ | }"; exit 1; fi
  rm -f "$t/toasts.log"
}

run ok 0 14;   expect "fast signature: no toast" ""
run slowlist 0 14; expect "unanswered key list: unreachable toast, then cleared" "unreachable " "clear"
run slow 0 14; expect "slow signature: waiting toast, then cleared" "waiting test key" "clear"
run fail 0 5;  expect "refused signature: refused toast" "refused test key"
run ok 0 14;   expect "next success clears the refused toast" "clear"
run fail 60 5; run fail 60 5
expect "cooldown holds back a repeat while a toast is up" "refused test key"
run ok 60 14;  expect "clearing resets the cooldown" "clear"
run fail 60 5; expect "after a clear, the next lock toasts at once" "refused test key"
run slowlist-fail 60 5
expect "a slow key-list answer leaves a refused toast up" ""
echo "all passed"
