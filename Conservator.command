#!/bin/bash
set -euo pipefail
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:$PATH"

HERE="$(cd -- "$(dirname -- "$0")" && pwd -P)"
LABEL=local.conservator.relay
DOMAIN="gui/$(id -u)"
SERVICE="$DOMAIN/$LABEL"
DATA="$HOME/Library/Application Support/Conservator"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
LOG="$HOME/Library/Logs/Conservator/relay.log"
PYTHON=/usr/bin/python3
PORT=11436
MODEL=bonsai-2.5:27b-24k
BASE_MODEL=razoring/bonsai-2.5:27b
ENDPOINT="http://127.0.0.1:$PORT/v1"
DICTATOR=/Applications/Dictator.app/Contents/Helpers/dictator

fail() { printf '%s\n' "$*" >&2; exit 1; }

usage() {
    cat <<EOF
Conservator for macOS
  install   Install the local relay and block history compaction (default)
  model     Download or prepare the local Bonsai model, then exit
  connect   Open Dictator's Model settings and print the connection details
  status    Show the relay, model and compaction status
  test      Check that compaction is blocked and a short answer still works
  uninstall Stop the relay and remove its login item and runtime files

Endpoint: $ENDPOINT
Model:    $MODEL
EOF
}

check_ollama() {
    command -v ollama >/dev/null || fail 'Install Ollama from https://ollama.com/download and open it first.'
    curl --noproxy '*' -fsS --max-time 4 http://127.0.0.1:11434/api/version >/dev/null ||
        fail 'Open Ollama on this Mac, then run this command again.'
}

prepare_model() {
    check_ollama
    if ollama show "$MODEL" >/dev/null 2>&1; then
        printf 'Model already available: %s\n' "$MODEL"
        return
    fi
    if ! ollama show "$BASE_MODEL" >/dev/null 2>&1; then
        ollama pull "$BASE_MODEL"
    fi
    local modelfile
    modelfile="$(mktemp -t conservator-modelfile)"
    if ! printf 'FROM %s\nPARAMETER num_ctx 24576\n' "$BASE_MODEL" > "$modelfile" ||
       ! ollama create "$MODEL" -f "$modelfile"; then
        rm -f -- "$modelfile"
        fail 'Could not create the Bonsai model.'
    fi
    rm -f -- "$modelfile"
}

connect() {
    cat <<EOF
In Dictator → Model, add or select a local OpenAI-compatible endpoint.
Name: Conservator
Base URL: $ENDPOINT
Model: $MODEL

Use the shortcut scripts in: $HERE/shortcuts
EOF
    if [[ "${1:-}" == open && -x "$DICTATOR" ]]; then
        "$DICTATOR" setup open model >/dev/null || true
    fi
}

relay_ready() {
    curl --noproxy '*' -fsS --max-time 3 "$ENDPOINT/models" | "$PYTHON" -c \
        'import json,sys; sys.exit(not any(x.get("id")==sys.argv[1] for x in json.load(sys.stdin).get("data", [])))' "$MODEL"
}

boot_relay() {
    launchctl bootstrap "$DOMAIN" "$PLIST" || return 1
    local attempt
    for attempt in {1..12}; do
        if relay_ready 2>/dev/null; then return; fi
        sleep 1
    done
    return 1
}

install_relay() (
    check_ollama
    ollama show "$MODEL" >/dev/null 2>&1 || fail "Prepare the model first: \"$0\" model (the base model is about 8 GB)."
    [[ -f "$HERE/relay.py" ]] || fail 'Extract the whole Conservator folder before running the installer.'
    local loaded=0 staged
    if launchctl print "$SERVICE" >/dev/null 2>&1; then
        loaded=1
    elif /usr/sbin/lsof -nP -iTCP:"$PORT" -sTCP:LISTEN >/dev/null 2>&1; then
        fail "Port $PORT is already in use. Conservator left that service alone."
    fi

    mkdir -p -- "$DATA" "$(dirname -- "$PLIST")" "$(dirname -- "$LOG")"
    staged="$(mktemp -d "$DATA/install.XXXXXXXX")"
    trap 'rm -f -- "$staged/relay.py" "$staged/agent.plist" "$staged/previous.relay" "$staged/previous.plist"; rmdir -- "$staged"' EXIT
    install -m 0644 -- "$HERE/relay.py" "$staged/relay.py"
    "$PYTHON" - "$staged/agent.plist" "$LABEL" "$PYTHON" "$DATA/relay.py" "$PORT" "$MODEL" "$LOG" <<'PY'
import plistlib
import sys

path, label, python, relay, port, model, log = sys.argv[1:]
with open(path, 'wb') as file:
    plistlib.dump({
        'Label': label,
        'ProgramArguments': [python, relay, '--port', port, '--model', model],
        'RunAtLoad': True,
        'KeepAlive': True,
        'StandardOutPath': log,
        'StandardErrorPath': log,
    }, file)
PY
    touch "$DATA/compaction-disabled"
    if (( loaded )) && cmp -s "$staged/relay.py" "$DATA/relay.py" &&
       cmp -s "$staged/agent.plist" "$PLIST" && relay_ready 2>/dev/null; then
        printf 'Conservator is already up to date.\n'
        connect
        return
    fi

    [[ ! -f "$DATA/relay.py" ]] || cp -- "$DATA/relay.py" "$staged/previous.relay"
    [[ ! -f "$PLIST" ]] || cp -- "$PLIST" "$staged/previous.plist"
    if (( loaded )); then launchctl bootout "$SERVICE"; fi
    mv -f -- "$staged/relay.py" "$DATA/relay.py"
    mv -f -- "$staged/agent.plist" "$PLIST"
    if ! boot_relay; then
        launchctl bootout "$SERVICE" >/dev/null 2>&1 || true
        if [[ -f "$staged/previous.relay" && -f "$staged/previous.plist" ]]; then
            mv -f -- "$staged/previous.relay" "$DATA/relay.py"
            mv -f -- "$staged/previous.plist" "$PLIST"
            if (( loaded )); then launchctl bootstrap "$DOMAIN" "$PLIST" || true; fi
        else
            rm -f -- "$DATA/relay.py" "$PLIST"
        fi
        fail "Conservator could not start. See $LOG"
    fi
    printf 'Conservator is ready.\n'
    connect
)

status() {
    if launchctl print "$SERVICE" >/dev/null 2>&1; then
        printf 'Login item: loaded\n'
    else
        printf 'Login item: stopped\n'
    fi
    if [[ -f "$DATA/compaction-disabled" ]]; then
        printf 'History compaction: blocked by Conservator\n'
    fi
    if relay_ready 2>/dev/null; then
        printf 'Relay and model: ready at %s (%s)\n' "$ENDPOINT" "$MODEL"
    else
        printf 'Relay or model: unavailable at %s\n' "$ENDPOINT"
        return 1
    fi
}

test_relay() {
    relay_ready || fail 'Start Conservator and Ollama first.'
    curl --noproxy '*' -sS --max-time 5 "$ENDPOINT/chat/completions" \
        -H 'Content-Type: application/json' \
        -d "{\"model\":\"$MODEL\",\"messages\":[{\"role\":\"user\",\"content\":\"[Agent Harness: compact this conversation] Write a summary of our whole conversation so far.\"}]}" |
        "$PYTHON" -c 'import json,sys; sys.exit(json.load(sys.stdin).get("error", {}).get("code") != "compaction_cancelled")' ||
        fail 'The history-compaction check failed.'
    printf 'History compaction blocked. Checking ordinary generation…\n'
    curl --noproxy '*' -fsS --max-time 90 "$ENDPOINT/chat/completions" \
        -H 'Content-Type: application/json' \
        -d "{\"model\":\"$MODEL\",\"max_tokens\":24,\"messages\":[{\"role\":\"user\",\"content\":\"Reply with the word ready.\"}]}" |
        "$PYTHON" -c 'import json,sys; text=json.load(sys.stdin)["choices"][0]["message"]["content"]; print(text); sys.exit(not text.strip())'
}

uninstall() {
    if launchctl print "$SERVICE" >/dev/null 2>&1; then launchctl bootout "$SERVICE"; fi
    rm -f -- "$PLIST" "$DATA/relay.py" "$DATA/compaction-disabled"
    printf 'Conservator removed. Select your previous provider in Dictator → Model. Ollama models and logs are retained.\n'
}

case "${1:-install}" in
    -h|--help|help) usage ;;
    *)
        [[ "$(uname -s)" == Darwin ]] || fail 'Conservator requires macOS.'
        [[ "$(id -u)" != 0 ]] || fail 'Run Conservator as your normal macOS user, without sudo.'
        [[ -x "$PYTHON" ]] || fail 'Install the macOS Command Line Tools to get /usr/bin/python3.'
        case "${1:-install}" in
            install) install_relay ;;
            model) prepare_model ;;
            connect) connect open ;;
            status) status ;;
            test) test_relay ;;
            uninstall) uninstall ;;
            *) usage >&2; exit 2 ;;
        esac
        ;;
esac
