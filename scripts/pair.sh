#!/usr/bin/env bash
#
# Step 2: interactive WhatsApp pairing.
#
# Runs the bridge in the foreground so the QR code prints to your terminal.
# On your phone: WhatsApp -> Settings -> Linked Devices -> Link a Device.
#
# Let history sync, then Ctrl-C. Re-run any time you need to re-authenticate.

set -euo pipefail

REPO_DIR="${WHATSAPP_MCP_DIR:-$HOME/whatsapp-mcp}"
BRIDGE_DIR="$REPO_DIR/whatsapp-bridge"
LABEL="com.daniel.whatsapp-bridge"

say()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[!]\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31m[x]\033[0m %s\n' "$*" >&2; exit 1; }

[ -x "$BRIDGE_DIR/whatsapp-bridge" ] || die "Bridge not built. Run ./scripts/setup.sh first."

# A running KeepAlive daemon holds port 8080 and would immediately restart
# itself mid-pairing. Stop it for the duration.
if launchctl list 2>/dev/null | grep -q "$LABEL"; then
  warn "Stopping the background bridge for pairing (it will be reloaded afterwards)"
  launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
  RESTORE_AGENT=1
else
  RESTORE_AGENT=0
fi

restore() {
  if [ "$RESTORE_AGENT" = "1" ]; then
    say "Restoring the background bridge"
    launchctl bootstrap "gui/$(id -u)" "$HOME/Library/LaunchAgents/$LABEL.plist" 2>/dev/null || true
  fi
}
trap restore EXIT

if lsof -nP -iTCP:8080 -sTCP:LISTEN >/dev/null 2>&1; then
  die "Port 8080 is already in use. Free it and retry."
fi

cat <<'EOF'

  A QR code will appear below.

    WhatsApp -> Settings -> Linked Devices -> Link a Device

  If the QR renders as mush, widen this window or zoom out.
  After it connects, let history sync, then press Ctrl-C.

EOF

# Working directory matters: the bridge writes its auth token to the
# RELATIVE path store/.bridge-token.
cd "$BRIDGE_DIR"
./whatsapp-bridge
