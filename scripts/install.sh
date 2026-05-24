#!/usr/bin/env bash
set -euo pipefail

# Install AirPods Agent. Works two ways:
#   * From a checkout:  scripts/install.sh
#   * Piped from curl:  curl -fsSL .../install.sh | bash   (clones the repo)

REPO_URL="${AIRPODS_AGENT_REPO:-https://github.com/coderpr0grammer/airpods-agent.git}"
BIN_DIR="${AIRPODS_AGENT_BIN_DIR:-"$HOME/.local/bin"}"

command -v swift >/dev/null 2>&1 || {
  echo "error: 'swift' not found. Install the Xcode Command Line Tools first:" >&2
  echo "  xcode-select --install" >&2
  exit 1
}

# Resolve the source root. When this file runs from a checkout the repo is one
# level up. When piped from curl there is no checkout, so clone into a cache dir.
SCRIPT_SOURCE="${BASH_SOURCE[0]:-}"
if [ -n "$SCRIPT_SOURCE" ] && [ -f "$SCRIPT_SOURCE" ]; then
  ROOT="$(cd "$(dirname "$SCRIPT_SOURCE")/.." && pwd)"
else
  ROOT=""
fi

if [ -z "$ROOT" ] || [ ! -f "$ROOT/Package.swift" ]; then
  command -v git >/dev/null 2>&1 || {
    echo "error: 'git' is required to fetch the source." >&2
    exit 1
  }
  ROOT="${AIRPODS_AGENT_SRC_DIR:-"$HOME/.cache/airpods-agent/src"}"
  echo "Fetching AirPods Agent source into $ROOT ..."
  if [ -d "$ROOT/.git" ]; then
    git -C "$ROOT" pull --ff-only
  else
    mkdir -p "$(dirname "$ROOT")"
    git clone --depth 1 "$REPO_URL" "$ROOT"
  fi
fi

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

case ":$PATH:" in
  *":$BIN_DIR:"*) ;;
  *)
    echo
    echo "Note: $BIN_DIR is not on your PATH. Add this line to your shell profile:"
    echo "  export PATH=\"$BIN_DIR:\$PATH\""
    ;;
esac
