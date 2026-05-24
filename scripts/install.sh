#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN_DIR="${AIRPODS_AGENT_BIN_DIR:-"$HOME/.local/bin"}"
RELEASE_BIN="$ROOT/.build/release/airpods-agent"

swift build -c release --package-path "$ROOT"
mkdir -p "$BIN_DIR"

ln -sf "$RELEASE_BIN" "$BIN_DIR/airpods-agent"

tee "$BIN_DIR/airpods-codex" >/dev/null <<'SCRIPT'
#!/usr/bin/env bash
set -euo pipefail

LOG_DIR="${AIRPODS_AGENT_LOG_DIR:-"$HOME/.local/state/airpods-agent"}"
mkdir -p "$LOG_DIR"

airpods-agent --audio-device default --voice-activated --inject-transcripts --inject-target-bundle-id frontmost ${AIRPODS_AGENT_ARGS:-} >"$LOG_DIR/codex.log" 2>&1 &
AIRPODS_AGENT_PID="$!"

cleanup() {
  kill "$AIRPODS_AGENT_PID" >/dev/null 2>&1 || true
}
trap cleanup EXIT INT TERM

codex "$@"
SCRIPT

tee "$BIN_DIR/airpods-claude" >/dev/null <<'SCRIPT'
#!/usr/bin/env bash
set -euo pipefail

LOG_DIR="${AIRPODS_AGENT_LOG_DIR:-"$HOME/.local/state/airpods-agent"}"
mkdir -p "$LOG_DIR"
OUTPUT_FILE="$LOG_DIR/claude-output.jsonl"
SETTINGS_FILE="$LOG_DIR/claude-airpods-settings.json"
rm -f "$OUTPUT_FILE"
touch "$OUTPUT_FILE"
HOOK_COMMAND="airpods-agent --claude-hook $OUTPUT_FILE"
cat > "$SETTINGS_FILE" <<JSON
{
  "hooks": {
    "Notification": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "$HOOK_COMMAND"
          }
        ]
      }
    ],
    "PreToolUse": [
      {
        "matcher": "*",
        "hooks": [
          {
            "type": "command",
            "command": "$HOOK_COMMAND"
          }
        ]
      }
    ],
    "PostToolUse": [
      {
        "matcher": "Bash|Write|Edit|MultiEdit",
        "hooks": [
          {
            "type": "command",
            "command": "$HOOK_COMMAND"
          }
        ]
      }
    ],
    "Stop": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "$HOOK_COMMAND"
          }
        ]
      }
    ]
  }
}
JSON

airpods-agent --audio-device default --voice-activated --inject-transcripts --inject-target-bundle-id frontmost --speak-output-file "$OUTPUT_FILE" ${AIRPODS_AGENT_ARGS:-} >"$LOG_DIR/claude.log" 2>&1 &
AIRPODS_AGENT_PID="$!"

cleanup() {
  kill "$AIRPODS_AGENT_PID" >/dev/null 2>&1 || true
}
trap cleanup EXIT INT TERM

claude --settings "$SETTINGS_FILE" "$@"
SCRIPT

chmod +x "$BIN_DIR/airpods-codex" "$BIN_DIR/airpods-claude"

cat <<EOF
Installed:
  $BIN_DIR/airpods-agent
  $BIN_DIR/airpods-codex
  $BIN_DIR/airpods-claude

Try:
  airpods-codex
  airpods-claude
EOF
