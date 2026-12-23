#!/usr/bin/env bash
# Standalone copy of xinliu-notify — reports Terminal AI task completion to 心流 (Xinliu).
# You can also install this automatically from 心流 -> 设置 -> AI Hooks.

set -u

PORT="${XINLIU_PORT:-47890}"
SOURCE="ai-cli"
EVENT="stop"
TITLE=""
MESSAGE=""
CWD="${PWD:-}"
TTY_DEV=""
CODEX_JSON=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --source) SOURCE="${2:-$SOURCE}"; shift 2 ;;
    --event) EVENT="${2:-$EVENT}"; shift 2 ;;
    --title) TITLE="${2:-}"; shift 2 ;;
    --message) MESSAGE="${2:-}"; shift 2 ;;
    --cwd) CWD="${2:-$CWD}"; shift 2 ;;
    --tty) TTY_DEV="${2:-}"; shift 2 ;;
    --port) PORT="${2:-$PORT}"; shift 2 ;;
    *)
      if [[ "$1" == "{"* ]]; then
        CODEX_JSON="$1"
      fi
      shift
      ;;
  esac
done

STDIN_DATA=""
if [[ ! -t 0 ]]; then
  STDIN_DATA="$(cat 2>/dev/null || true)"
fi
RAW_JSON="${STDIN_DATA:-${CODEX_JSON:-}}"

if [[ -z "$TTY_DEV" ]]; then
  PID="$$"
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    INFO="$(/bin/ps -o ppid=,tty= -p "$PID" 2>/dev/null || true)"
    [[ -z "$INFO" ]] && break
    PPID_NEXT="$(echo "$INFO" | awk '{print $1}')"
    CUR_TTY="$(echo "$INFO" | awk '{print $2}')"
    if [[ -n "$CUR_TTY" && "$CUR_TTY" != "??" && "$CUR_TTY" != "?" ]]; then
      TTY_DEV="/dev/${CUR_TTY#/dev/}"
      break
    fi
    [[ -z "$PPID_NEXT" || "$PPID_NEXT" == "1" || "$PPID_NEXT" == "$PID" ]] && break
    PID="$PPID_NEXT"
  done
fi

/usr/bin/env python3 - "$SOURCE" "$EVENT" "$TITLE" "$MESSAGE" "$CWD" "$TTY_DEV" "$PORT" "$RAW_JSON" <<'PY' >/dev/null 2>&1 || true
import json, os, sys, urllib.request

source, event, title, message, cwd, tty_dev, port, raw_json = sys.argv[1:9]
session_id = ""
model_name = ""

if raw_json.strip():
    try:
        hook = json.loads(raw_json)
        if isinstance(hook, dict):
            ws_paths = hook.get("workspacePaths")
            if isinstance(ws_paths, list) and ws_paths and not hook.get("cwd"):
                cwd = str(ws_paths[0])
            else:
                cwd = hook.get("cwd") or cwd
            session_id = str(
                hook.get("conversationId")
                or hook.get("session_id")
                or hook.get("sessionId")
                or hook.get("thread_id")
                or ""
            )
            model_name = str(hook.get("modelName") or hook.get("model") or "")
            hook_event = (hook.get("hookEventName") or hook.get("hook_event_name") or hook.get("type") or "").lower()
            if "notification" in hook_event:
                event = "notification"
            elif "sessionstart" in hook_event or "session_start" in hook_event:
                event = "session_start"
            elif "userprompt" in hook_event:
                event = "prompt"
            if not message:
                raw_msg = (
                    hook.get("message")
                    or hook.get("lastUserInput")
                    or hook.get("prompt")
                    or hook.get("last-assistant-message")
                    or hook.get("last_assistant_message")
                    or hook.get("notification_type")
                    or ""
                )
                if isinstance(raw_msg, str) and raw_msg.strip():
                    first_line = raw_msg.strip().splitlines()[0].strip()
                    message = (first_line[:44] + "…") if len(first_line) > 44 else first_line
    except Exception:
        pass

term_num_raw = os.environ.get("XINLIU_TERMINAL_NUMBER", "").strip()
term_num = int(term_num_raw) if term_num_raw.isdigit() else None

payload = {
    "source": source,
    "event": event,
    "title": title or None,
    "message": message or None,
    "cwd": cwd or None,
    "tty": tty_dev or None,
    "sessionId": session_id or None,
    "modelName": model_name or None,
    "app": os.environ.get("XINLIU_APP") or None,
    "terminalId": os.environ.get("XINLIU_TERMINAL_ID") or None,
    "projectId": os.environ.get("XINLIU_PROJECT_ID") or None,
    "projectName": os.environ.get("XINLIU_PROJECT_NAME") or None,
    "terminalNumber": term_num,
}
data = json.dumps(payload).encode("utf-8")
req = urllib.request.Request(
    f"http://127.0.0.1:{port}/api/notify",
    data=data,
    headers={"Content-Type": "application/json"},
    method="POST",
)
try:
    with urllib.request.urlopen(req, timeout=1.5):
        pass
except Exception:
    pass
PY

if [[ "$SOURCE" == "antigravity" ]]; then
  printf '{}\n'
fi

exit 0
