#!/usr/bin/env bash
#
# Step 3: install the LaunchAgent so the bridge survives reboots.
#
# `go run .` (and ./scripts/pair.sh) die when the terminal closes. The bridge
# has to be running for any tool call to work, so it needs to be a service.

set -euo pipefail

REPO_DIR="${WHATSAPP_MCP_DIR:-$HOME/whatsapp-mcp}"
BRIDGE_DIR="$REPO_DIR/whatsapp-bridge"
LABEL="com.daniel.whatsapp-bridge"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"

say()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[!]\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31m[x]\033[0m %s\n' "$*" >&2; exit 1; }

[ -x "$BRIDGE_DIR/whatsapp-bridge" ] || die "Bridge not built. Run ./scripts/setup.sh first."

if [ ! -f "$BRIDGE_DIR/store/.bridge-token" ]; then
  warn "No auth token yet - you probably have not paired. Run ./scripts/pair.sh first."
fi

mkdir -p "$HOME/Library/LaunchAgents"

say "Writing $PLIST"
cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>$BRIDGE_DIR/whatsapp-bridge</string>
  </array>
  <!-- Load-bearing: the bridge reads and writes its auth token at the
       RELATIVE path store/.bridge-token. Wrong working directory means the
       token lands where the MCP server will not find it, and every call 401s. -->
  <key>WorkingDirectory</key><string>$BRIDGE_DIR</string>
  <key>EnvironmentVariables</key>
  <dict>
    <key>WHATSAPP_BRIDGE_PORT</key><string>8080</string>
  </dict>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>StandardOutPath</key><string>/tmp/whatsapp-bridge.log</string>
  <key>StandardErrorPath</key><string>/tmp/whatsapp-bridge.err.log</string>
</dict>
</plist>
EOF

plutil -lint "$PLIST" >/dev/null || die "Generated plist is malformed"

# bootout/bootstrap is the modern replacement for load -w; booting out an
# agent that is not loaded is not an error here.
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$PLIST"

sleep 3
if launchctl list | grep -q "$LABEL"; then
  say "Bridge service is loaded."
else
  die "Service failed to load. Check /tmp/whatsapp-bridge.err.log"
fi

cat <<EOF

  Logs:     tail -f /tmp/whatsapp-bridge.log
  Restart:  launchctl kickstart -k gui/\$(id -u)/$LABEL
  Remove:   launchctl bootout gui/\$(id -u)/$LABEL

EOF
