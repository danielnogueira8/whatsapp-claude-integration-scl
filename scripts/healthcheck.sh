#!/usr/bin/env bash
#
# Preflight check. Run this when the weekly send fails, or before you trust
# the schedule. Walks the chain in dependency order and stops being useful
# exactly where the chain is broken.

set -uo pipefail

REPO_DIR="${WHATSAPP_MCP_DIR:-$HOME/whatsapp-mcp}"
BRIDGE_DIR="$REPO_DIR/whatsapp-bridge"
SERVER_DIR="$REPO_DIR/whatsapp-mcp-server"
LABEL="com.daniel.whatsapp-bridge"
CONFIG="$HOME/Library/Application Support/Claude/claude_desktop_config.json"
PORT="${WHATSAPP_BRIDGE_PORT:-8080}"

pass=0; fail=0
ok()   { printf '  \033[1;32mok\033[0m    %s\n' "$*"; pass=$((pass+1)); }
bad()  { printf '  \033[1;31mFAIL\033[0m  %s\n' "$*"; fail=$((fail+1)); }
note() { printf '        %s\n' "$*"; }

echo
echo "WhatsApp -> Claude health check"
echo

# 1. Binary
if [ -x "$BRIDGE_DIR/whatsapp-bridge" ]; then
  ok "bridge binary built"
else
  bad "bridge binary missing"
  note "fix: ./scripts/setup.sh"
fi

# 2. Paired. The store file is created on first start, BEFORE any pairing
# happens, so its mere existence proves nothing. The whatsmeow_device table
# is what actually gets a row when a phone links.
WA_DB="$BRIDGE_DIR/store/whatsapp.db"
if [ ! -f "$WA_DB" ]; then
  bad "no session store - bridge has never started"
  note "fix: ./scripts/pair.sh"
elif ! command -v sqlite3 >/dev/null 2>&1; then
  note "sqlite3 unavailable; skipping pairing check"
elif [ "$(sqlite3 "$WA_DB" 'SELECT COUNT(*) FROM whatsmeow_device;' 2>/dev/null || echo 0)" -gt 0 ]; then
  ok "phone is linked (whatsmeow_device has a row)"
else
  bad "no linked device - the bridge will sit at 'Waiting for QR code scan'"
  note "fix: ./scripts/pair.sh   (the REST API does not open until pairing completes)"
fi

# 3. Token
TOKEN_FILE="$BRIDGE_DIR/store/.bridge-token"
if [ -s "$TOKEN_FILE" ]; then
  ok "bridge auth token present"
else
  bad "no auth token at $TOKEN_FILE"
  note "the bridge writes this on first start; run ./scripts/pair.sh"
fi

# 4. Service
if launchctl list 2>/dev/null | grep -q "$LABEL"; then
  ok "LaunchAgent loaded"
else
  bad "LaunchAgent not loaded"
  note "fix: ./scripts/install-agent.sh"
fi

# 5. Listening
if lsof -nP -iTCP:"$PORT" -sTCP:LISTEN >/dev/null 2>&1; then
  ok "bridge listening on port $PORT"
else
  bad "nothing listening on port $PORT"
  note "the REST API only opens AFTER pairing - if the check above failed,"
  note "fix that first; the bridge is idling at the QR prompt."
  note "otherwise check: tail /tmp/whatsapp-bridge.log /tmp/whatsapp-bridge.err.log"
fi

# 6. Authenticated round-trip. An unauthenticated probe must be rejected and
# an authenticated one accepted; that distinguishes "bridge down" from
# "token mismatch", which are different bugs with the same symptom.
if [ -s "$TOKEN_FILE" ]; then
  TOKEN="$(tr -d '\n' < "$TOKEN_FILE")"
  code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 \
      -H "Authorization: Bearer $TOKEN" \
      -H "Content-Type: application/json" \
      -X POST "http://127.0.0.1:$PORT/api/send" \
      -d '{"recipient":"","message":""}' 2>/dev/null)
  case "$code" in
    401|403) bad "bridge rejected our token (HTTP $code) - token mismatch"
             note "fix: unset WHATSAPP_BRIDGE_TOKEN so the file is used" ;;
    000)     bad "no response from bridge" ;;
    *)       ok  "authenticated request accepted (HTTP $code)" ;;
  esac

  anon=$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 \
      -X POST "http://127.0.0.1:$PORT/api/send" -d '{}' 2>/dev/null)
  if [ "$anon" = "401" ] || [ "$anon" = "403" ]; then
    ok "unauthenticated requests are rejected"
  else
    bad "bridge answered an unauthenticated request (HTTP $anon)"
  fi
fi

# 7. Claude Desktop wiring. The python block reports its own lines and exits
# non-zero if anything is wrong, so the shell tallies stay accurate.
if [ -f "$CONFIG" ]; then
  if CONFIG="$CONFIG" SERVER_DIR="$SERVER_DIR" python3 <<'PY'
import json, os, sys

problems = 0

def ok(msg):
    print(f"  \033[1;32mok\033[0m    {msg}")

def bad(msg, hint=None):
    global problems
    problems += 1
    print(f"  \033[1;31mFAIL\033[0m  {msg}")
    if hint:
        print(f"        {hint}")

cfg_path = os.environ["CONFIG"]
try:
    cfg = json.load(open(cfg_path, encoding="utf-8"))
except Exception as exc:
    bad(f"claude_desktop_config.json is not valid JSON: {exc}")
    sys.exit(1)

wa = cfg.get("mcpServers", {}).get("whatsapp")
if not wa:
    bad("no 'whatsapp' entry in claude_desktop_config.json",
        "run ./scripts/setup.sh with Claude Desktop QUIT (Cmd-Q) - "
        "a running app rewrites this file and discards edits")
    sys.exit(1)

ok("'whatsapp' entry present")

cmd = wa.get("command", "")
if os.path.isabs(cmd) and os.path.exists(cmd):
    ok("uv command path is absolute and exists")
else:
    bad(f"command not usable: {cmd!r}",
        "Claude Desktop does not inherit your shell PATH; use the output of `which uv`")

env = wa.get("env", {})
for key in ("WHATSAPP_DB_PATH", "WHATSMEOW_DB_PATH"):
    val = env.get(key)
    if not val:
        bad(f"{key} unset (relative default resolves against the wrong cwd)")
    elif not os.path.isabs(val):
        bad(f"{key} is relative: {val}")
    else:
        ok(f"{key} is absolute")

sys.exit(1 if problems else 0)
PY
  then
    pass=$((pass+1))
  else
    fail=$((fail+1))
  fi
else
  bad "claude_desktop_config.json not found"
fi

echo
if [ "$fail" -eq 0 ]; then
  printf '\033[1;32mAll %d checks passed.\033[0m\n\n' "$pass"
else
  printf '\033[1;31m%d check(s) failed\033[0m, %d passed.\n\n' "$fail" "$pass"
  exit 1
fi
