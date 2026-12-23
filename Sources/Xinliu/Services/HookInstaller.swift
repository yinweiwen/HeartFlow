import Foundation

/// Installs the `~/.local/bin/xinliu-notify` CLI helper script and safely configures
/// AI CLI hooks for Claude Code, Gemini CLI, and Codex CLI.
enum HookInstaller {
    static var helperScriptURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/bin/xinliu-notify")
    }

    static var helperScriptPath: String {
        helperScriptURL.path
    }

    static var isHelperInstalled: Bool {
        FileManager.default.isExecutableFile(atPath: helperScriptPath)
    }

    static var isClaudeHooksInstalled: Bool {
        hasXinliuHook(in: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/settings.json"))
    }

    static var isGeminiHooksInstalled: Bool {
        hasXinliuHook(in: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini/settings.json"))
    }

    static var isCodexHooksInstalled: Bool {
        hasXinliuHook(in: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/hooks.json"))
    }

    static var isAntigravityHooksInstalled: Bool {
        hasXinliuHook(in: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini/config/hooks.json"))
    }

    private static func hasXinliuHook(in url: URL) -> Bool {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return false }
        return text.contains("xinliu-notify")
    }

    static func installHelperScript(port: UInt16 = 47890) throws {
        let dir = helperScriptURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let content = helperScriptSource(port: port)
        try content.write(to: helperScriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helperScriptPath)
    }

    /// Auto-upgrades `~/.local/bin/xinliu-notify` if missing or from an older version.
    static func ensureHelperScriptUpToDate(port: UInt16 = 47890) {
        if let existing = try? String(contentsOf: helperScriptURL, encoding: .utf8),
           existing.contains("XINLIU_TERMINAL_ID"),
           existing.contains("conversationId") {
            return
        }
        try? installHelperScript(port: port)
    }

    /// Safely merges Xinliu's Stop & Notification hooks into `~/.claude/settings.json`.
    static func installClaudeCodeHooks(port: UInt16 = 47890) throws -> String {
        try installHelperScript(port: port)
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/settings.json")
        try mergeJSONHooks(
            settingsURL: url,
            eventCommands: [
                "Stop": "\(helperScriptPath) --source claude-code --event stop",
                "Notification": "\(helperScriptPath) --source claude-code --event notification"
            ]
        )
        return url.path
    }

    /// Safely merges Xinliu's AfterAgent & Notification hooks into `~/.gemini/settings.json`.
    static func installGeminiCLIHooks(port: UInt16 = 47890) throws -> String {
        try installHelperScript(port: port)
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini/settings.json")
        try mergeJSONHooks(
            settingsURL: url,
            eventCommands: [
                "AfterAgent": "\(helperScriptPath) --source gemini-cli --event stop",
                "Notification": "\(helperScriptPath) --source gemini-cli --event notification"
            ]
        )
        return url.path
    }

    /// Safely merges Xinliu's SessionStart, UserPromptSubmit & Stop hooks into `~/.codex/hooks.json`
    /// without touching `~/.codex/config.toml` notify.
    static func installCodexHooks(port: UInt16 = 47890) throws -> String {
        try installHelperScript(port: port)
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex/hooks.json")
        try mergeJSONHooks(
            settingsURL: url,
            eventCommands: [
                "SessionStart": "\(helperScriptPath) --source codex --event session_start",
                "UserPromptSubmit": "\(helperScriptPath) --source codex --event prompt",
                "Stop": "\(helperScriptPath) --source codex --event stop"
            ]
        )
        return url.path
    }

    /// Safely merges Xinliu's SessionStart & Stop hooks into Antigravity's global `~/.gemini/config/hooks.json`.
    /// Antigravity uses named top-level hook blocks with flat arrays for SessionStart and Stop.
    static func installAntigravityHooks(port: UInt16 = 47890) throws -> String {
        try installHelperScript(port: port)
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini/config/hooks.json")
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)

        var root: [String: Any] = [:]
        if let data = try? Data(contentsOf: url),
           let existing = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            root = existing
        }

        root["xinliu-session-tracker"] = [
            "enabled": true,
            "SessionStart": [
                [
                    "type": "command",
                    "command": "\(helperScriptPath) --source antigravity --event session_start",
                    "timeout": 5
                ]
            ],
            "Stop": [
                [
                    "type": "command",
                    "command": "\(helperScriptPath) --source antigravity --event stop",
                    "timeout": 5
                ]
            ]
        ]

        let outData = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
        try outData.write(to: url, options: .atomic)
        return url.path
    }

    static func codexSnippet() -> String {
        """
        # 方式 A（推荐，已支持上方一键安装，不覆盖原有 config.toml notify）：
        # ~/.codex/hooks.json 中注册 Stop Hook

        # 方式 B（旧版 Codex CLI 兼容，添加到 ~/.codex/config.toml 顶层）：
        notify = ["\(helperScriptPath)", "--source", "codex", "--event", "stop"]
        """
    }

    static func manualCurlSnippet(port: UInt16 = 47890) -> String {
        """
        \(helperScriptPath) --source custom --event done --message "构建完成"
        # 或直接 HTTP 调用：
        curl -s -X POST http://127.0.0.1:\(port)/api/notify \\
          -H 'Content-Type: application/json' \\
          -d '{"source":"claude-code","event":"stop","message":"重构已完成","cwd":"'"$PWD"'"}'
        """
    }

    private static func mergeJSONHooks(settingsURL: URL, eventCommands: [String: String]) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: settingsURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        var root: [String: Any] = [:]
        if let data = try? Data(contentsOf: settingsURL),
           let existing = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            root = existing
        }

        var hooks = (root["hooks"] as? [String: Any]) ?? [:]

        for (eventName, command) in eventCommands {
            var eventEntries = (hooks[eventName] as? [[String: Any]]) ?? []
            let alreadyInstalled = eventEntries.contains { entry in
                guard let innerHooks = entry["hooks"] as? [[String: Any]] else { return false }
                return innerHooks.contains { ($0["command"] as? String)?.contains("xinliu-notify") == true }
            }
            if !alreadyInstalled {
                let newEntry: [String: Any] = [
                    "matcher": "",
                    "hooks": [
                        [
                            "type": "command",
                            "command": command
                        ]
                    ]
                ]
                eventEntries.append(newEntry)
            }
            hooks[eventName] = eventEntries
        }

        root["hooks"] = hooks
        let outData = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
        try outData.write(to: settingsURL, options: .atomic)
    }

    static func helperScriptSource(port: UInt16 = 47890) -> String {
        """
        #!/usr/bin/env bash
        # xinliu-notify — Reports AI CLI task completion / notifications to 心流 (Xinliu)
        # Works reliably even when invoked from piped hook subprocesses (Claude Code, Gemini CLI, Codex).

        set -u

        PORT="${XINLIU_PORT:-\(port)}"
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
              # Codex CLI passes a JSON payload as the final positional argument
              if [[ "$1" == "{"* ]]; then
                CODEX_JSON="$1"
              fi
              shift
              ;;
          esac
        done

        # Read stdin JSON if available (non-blocking when stdin is a pipe from Claude Code / Gemini CLI)
        STDIN_DATA=""
        if [[ ! -t 0 ]]; then
          STDIN_DATA="$(cat 2>/dev/null || true)"
        fi
        RAW_JSON="${STDIN_DATA:-${CODEX_JSON:-}}"

        # Walk up the process tree to recover the parent Terminal.app TTY even under piped hook execution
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

        # Build JSON safely using python3 (available on macOS) and send with short timeout so AI CLIs never block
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

        # Antigravity hooks require valid JSON on stdout (strict protojson contract)
        if [[ "$SOURCE" == "antigravity" ]]; then
          printf '{}\n'
        fi

        exit 0
        """
    }
}
