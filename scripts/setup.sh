#!/usr/bin/env bash
#
# WhatsApp -> Claude, weekly group reports.
# Idempotent setup for macOS. Safe to re-run.
#
# What this does NOT do: pair your phone (Step 2, interactive) or install
# the LaunchAgent (Step 3, after pairing). Those are separate scripts so
# that a KeepAlive daemon never fights the interactive QR session for
# port 8080.

set -euo pipefail

REPO_DIR="${WHATSAPP_MCP_DIR:-$HOME/whatsapp-mcp}"
UPSTREAM="https://github.com/verygoodplugins/whatsapp-mcp.git"
BRIDGE_DIR="$REPO_DIR/whatsapp-bridge"
SERVER_DIR="$REPO_DIR/whatsapp-mcp-server"
OUTBOX="$HOME/.local/share/whatsapp-mcp/outbox"

say()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[!]\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31m[x]\033[0m %s\n' "$*" >&2; exit 1; }

[ "$(uname -s)" = "Darwin" ] || die "This runbook targets macOS."

# --- Prerequisites -----------------------------------------------------
say "Checking prerequisites"

command -v brew >/dev/null 2>&1 || die "Homebrew required: https://brew.sh"

for f in go ffmpeg; do
  if ! command -v "$f" >/dev/null 2>&1; then
    say "Installing $f"
    brew install "$f"
  fi
done

# uv installs to ~/.local/bin and is NOT on PATH in a fresh shell.
UV_BIN="$HOME/.local/bin/uv"
if [ ! -x "$UV_BIN" ]; then
  if command -v uv >/dev/null 2>&1; then
    UV_BIN="$(command -v uv)"
  else
    say "Installing uv"
    curl -LsSf https://astral.sh/uv/install.sh | sh
  fi
fi
[ -x "$UV_BIN" ] || die "uv not found after install"

say "go      $(go version | awk '{print $3}')"
say "python  $(python3 --version | awk '{print $2}')"
say "uv      $("$UV_BIN" --version | awk '{print $2}')"

# --- Clone -------------------------------------------------------------
if [ -d "$REPO_DIR/.git" ]; then
  say "Upstream already cloned at $REPO_DIR"
else
  say "Cloning upstream into $REPO_DIR"
  git clone "$UPSTREAM" "$REPO_DIR"
fi

[ -d "$BRIDGE_DIR" ] || die "Missing $BRIDGE_DIR - unexpected upstream layout"
[ -d "$SERVER_DIR" ] || die "Missing $SERVER_DIR - unexpected upstream layout"

# --- Build -------------------------------------------------------------
say "Building the Go bridge (first build downloads modules, ~1 min)"
( cd "$BRIDGE_DIR" && go build -o whatsapp-bridge . )
[ -x "$BRIDGE_DIR/whatsapp-bridge" ] || die "Bridge binary not produced"

say "Resolving Python dependencies"
( cd "$SERVER_DIR" && "$UV_BIN" sync )

# --- Outbox ------------------------------------------------------------
# The bridge confines outbound media to this directory (symlinks resolved).
# It is already the built-in default, so WHATSAPP_MEDIA_ROOTS is not needed
# unless you want to allow additional directories.
say "Creating media outbox at $OUTBOX"
mkdir -p "$OUTBOX"

# --- Claude Desktop config --------------------------------------------
say "Merging the 'whatsapp' server into claude_desktop_config.json"
CONFIG="$HOME/Library/Application Support/Claude/claude_desktop_config.json"
mkdir -p "$(dirname "$CONFIG")"
[ -f "$CONFIG" ] || echo '{"mcpServers":{}}' > "$CONFIG"

cp "$CONFIG" "$CONFIG.bak-$(date +%Y%m%d-%H%M%S)"

UV_BIN="$UV_BIN" SERVER_DIR="$SERVER_DIR" BRIDGE_DIR="$BRIDGE_DIR" \
CONFIG="$CONFIG" python3 <<'PY'
import json, os, sys

config     = os.environ["CONFIG"]
store      = os.path.join(os.environ["BRIDGE_DIR"], "store")

entry = {
    "command": os.environ["UV_BIN"],
    "args": ["--directory", os.environ["SERVER_DIR"], "run", "main.py"],
    # Absolute paths matter here. Claude Desktop launches this server with an
    # arbitrary working directory, and the MCP server derives the bridge-token
    # path from dirname(WHATSMEOW_DB_PATH). Relative values silently break auth
    # and every tool call comes back 401.
    "env": {
        "WHATSAPP_DB_PATH":  os.path.join(store, "messages.db"),
        "WHATSMEOW_DB_PATH": os.path.join(store, "whatsapp.db"),
        "WHATSAPP_API_URL":  "http://localhost:8080/api",
    },
}

try:
    with open(config, encoding="utf-8") as fh:
        cfg = json.load(fh)
except json.JSONDecodeError as exc:
    sys.exit(f"Existing config is not valid JSON ({exc}). Fix it by hand; a backup was made.")

servers = cfg.setdefault("mcpServers", {})
kept = sorted(k for k in servers if k != "whatsapp")
servers["whatsapp"] = entry

with open(config, "w", encoding="utf-8") as fh:
    json.dump(cfg, fh, indent=2)
    fh.write("\n")

print(f"    preserved existing servers: {kept or 'none'}")
PY

cat <<EOF

$(say "Setup complete.")

Next:
  1. Pair your phone:      ./scripts/pair.sh
  2. Install the service:  ./scripts/install-agent.sh
  3. Quit Claude Desktop completely (Cmd-Q) and reopen.

EOF
