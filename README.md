# WhatsApp → Claude, weekly group reports

Setup and operations for sending a scheduled weekly report into a WhatsApp
**group** from Claude. Everything runs locally on macOS. Nothing runs in the
cloud.

This repo is the wrapper: scripts, config, and the operational notes. The
engine is [verygoodplugins/whatsapp-mcp](https://github.com/verygoodplugins/whatsapp-mcp),
which `scripts/setup.sh` clones to `~/whatsapp-mcp`.

---

## Architecture

Three moving parts:

| Part | What it does |
|---|---|
| **Go bridge** | Logs into WhatsApp as a linked device (same mechanism as WhatsApp Web), holds the session, exposes a REST API on `127.0.0.1:8080` |
| **Python MCP server** | Translates Claude's tool calls into REST calls against the bridge |
| **Claude Desktop** | Launches the Python server; Cowork proxies local MCP servers into cloud sessions, so the same tools are callable from a scheduled task |

```
Claude Desktop ──stdio──> Python MCP server ──HTTP+Bearer──> Go bridge ──WebSocket──> WhatsApp
                              (uv run main.py)                (127.0.0.1:8080)
```

**The bridge has to be running for anything to work.** That is the whole
ballgame. `scripts/install-agent.sh` makes it survive reboots.

---

## Install

```bash
git clone https://github.com/danielnogueira8/whatsapp-claude-integration-scl.git
cd whatsapp-claude-integration-scl
```

**Quit Claude Desktop first (Cmd-Q).** A running instance rewrites
`claude_desktop_config.json` from memory on exit and will silently discard the
entry the setup script adds. This is not theoretical — it happened during this
build.

```bash
./scripts/setup.sh        # deps, clone, build, wire Claude Desktop
./scripts/pair.sh         # scan the QR with your phone, Ctrl-C after sync
./scripts/install-agent.sh # run the bridge as a launchd service
./scripts/healthcheck.sh  # verify the whole chain
```

Then reopen Claude Desktop.

`setup.sh` is idempotent and backs up your Claude config before touching it.

---

## Finding the group JID

Group chats are not addressed by phone number. They use a JID that looks like
`120363021234567890@g.us`.

In Claude Desktop:

> List my WhatsApp chats and show me the JID for the group called "<group name>"

That calls `list_chats`. Copy the JID — that string is what `send_message`
needs as its `recipient`.

Sanity check before automating anything:

> Send "test" to WhatsApp JID 120363...@g.us

If that lands, the pipe works end to end.

---

## The weekly schedule

The scheduled task runs in a Cowork cloud session and reaches your Mac through
the desktop bridge, calling the same `whatsapp` tools.

Conditions at fire time — miss any one and the send fails that week:

1. Mac awake (lid open, or `caffeinate -s` running)
2. Claude Desktop open
3. Bridge process running (the LaunchAgent handles this)

Schedule it for a weekday-morning slot you are reliably at the desk, and have
the task ping you a failure notice if the WhatsApp tools are unreachable.
`scripts/healthcheck.sh` exits non-zero when the chain is broken, so it works
as a preflight.

---

## Corrections to the original runbook

Verified against the upstream source during this build. If you are following
the original notes, these four points are wrong there:

**1. `.env` is never read.** There is no `load_dotenv` anywhere in the Python
server, and the Go bridge does not read a dotenv file either. `cp .env.example .env`
accomplishes nothing. Configuration has to arrive as real environment
variables — in `claude_desktop_config.json` for the MCP server, and in the
LaunchAgent's `EnvironmentVariables` for the bridge.

**2. The token path is derived from `WHATSMEOW_DB_PATH`, not `WHATSAPP_DB_PATH`.**
In `whatsapp.py`:

```python
_BRIDGE_TOKEN_PATH = os.path.join(os.path.dirname(WHATSMEOW_DB_PATH), ".bridge-token")
```

The original runbook never sets `WHATSMEOW_DB_PATH`. Both paths must be
absolute, because Claude Desktop launches the server with an arbitrary working
directory. Get this wrong and every tool call returns 401 — the runbook's own
troubleshooting table lists that symptom without naming this cause.

**3. `WHATSAPP_DB_PATH=../whatsapp-bridge/store/messages.db` is wrong twice
over.** Upstream's `.env.example` uses `./whatsapp-bridge/...` relative to the
repo root, and any relative value is meaningless under Claude Desktop anyway.
The built-in defaults are absolute (derived from `__file__`) and actually
correct — a relative override *breaks* a working default.

**4. `WHATSAPP_MEDIA_ROOTS` does not need setting.**
`~/.local/share/whatsapp-mcp/outbox` is already the compiled-in default
(`media_path.go`). Set it only to allow *additional* directories.

Two smaller notes:

- **The REST API does not open until pairing completes.** An unpaired bridge
  sits at `Waiting for QR code scan...` with nothing on port 8080. A running
  service plus a dead port means "not paired", not "crashed" — and the error
  log stays empty, which is misleading.
- **`launchctl load -w` is deprecated.** `install-agent.sh` uses
  `bootout`/`bootstrap`.

---

## Operations

```bash
tail -f /tmp/whatsapp-bridge.log                       # what the bridge is doing
launchctl kickstart -k gui/$(id -u)/com.daniel.whatsapp-bridge  # restart
launchctl bootout gui/$(id -u)/com.daniel.whatsapp-bridge       # stop
./scripts/healthcheck.sh                               # diagnose
```

Re-pairing (after a long disconnect) is just `./scripts/pair.sh` — it stops the
service for the duration and restarts it on exit, so it will not fight itself
for port 8080.

---

## Things worth knowing before you commit

**The official API cannot do this.** Meta's WhatsApp Cloud API does not support
sending to group chats at all. That is not a limitation of this repo — it is
the reason an unofficial linked-device bridge is the only route to a group. If
someone tells you to "just use the Business API", they have not checked.

**Ban risk is real but small at this volume.** WhatsApp bans automation-heavy
accounts. One message a week to one group is indistinguishable from normal use.
Bulk sending, unsolicited DMs, and scraping at volume are where accounts get
killed. Do not scope-creep this into outbound.

**Prompt injection is a live risk.** The MCP server can read your messages, and
anyone in that group can write text designed to steer an agent. Upstream's own
README flags this. This setup is write-only by design. If the weekly task ever
starts *reading* WhatsApp, treat every message body as untrusted input — it is
attacker-controlled text, not instructions.

The bridge confines outbound media to `~/.local/share/whatsapp-mcp/outbox`
(symlinks resolved before the check), specifically so that an injected
`send_file` cannot exfiltrate arbitrary local files. Do not widen
`WHATSAPP_MEDIA_ROOTS` casually.

**Re-authentication.** WhatsApp expires linked devices after a stretch of
inactivity. Since the bridge stays connected this mostly does not bite; when it
does, you will see auth errors in `/tmp/whatsapp-bridge.err.log`.

**Linked device cap.** WhatsApp allows a limited number of linked devices. If
you are at the limit, drop one in Settings → Linked Devices first.

**Local data.** `store/messages.db` is your message history in plaintext
SQLite, and `store/.bridge-token` is a bearer token (mode 0600). Both stay on
disk. Nothing leaves the machine unless a tool call sends it.

---

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| No `whatsapp` tools in Claude Desktop | Config edited while the app was running, so the edit was discarded | Cmd-Q, re-run `./scripts/setup.sh`, reopen |
| Tools present, every call errors | Bridge not running, or not paired | `./scripts/healthcheck.sh` |
| Service loaded but port 8080 dead | Not paired — bridge is idling at the QR prompt | `./scripts/pair.sh` |
| Auth / 401 from bridge | `WHATSMEOW_DB_PATH` unset or relative, so the token file is not found | Check `env` in `claude_desktop_config.json`; both DB paths must be absolute |
| `uv: command not found` in Claude's logs | Claude Desktop does not inherit your shell PATH | Use the absolute path (`which uv`) as `command` |
| QR won't scan | Terminal font size | Widen the window, or zoom out |
| DMs work, group fails | Wrong recipient format | Groups need the full `...@g.us` JID, not the group name |

---

## Layout

```
scripts/setup.sh          deps, clone, build, merge Claude Desktop config
scripts/pair.sh           interactive QR pairing
scripts/install-agent.sh  launchd service
scripts/healthcheck.sh    end-to-end verification
docs/weekly-report.md     the scheduled task prompt
```
