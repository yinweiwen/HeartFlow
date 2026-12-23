import AppKit
import Combine
import Foundation

@MainActor
final class AgentSessionStore: ObservableObject {
    @Published var sessions: [AgentSession] = []
    @Published var customGroups: [String] = ["工作", "架构排查", "工具开发", "其他"]
    @Published var liveOpenSessionIds: Set<UUID> = []
    @Published var isImporting: Bool = false
    @Published var statusMessage: String?

    private let storeURL: URL
    private let groupsURL: URL
    private let inMemoryOnly: Bool

    init(inMemoryOnly: Bool = false) {
        self.inMemoryOnly = inMemoryOnly
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/xinliu", isDirectory: true)
        self.storeURL = dir.appendingPathComponent("agent-sessions.json")
        self.groupsURL = dir.appendingPathComponent("agent-groups.json")
        if !inMemoryOnly {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            load()
        }
    }

    func load() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let data = try? Data(contentsOf: storeURL),
           let loaded = try? decoder.decode([AgentSession].self, from: data) {
            sessions = loaded
        }
        if let data = try? Data(contentsOf: groupsURL),
           let loadedGroups = try? JSONDecoder().decode([String].self, from: data),
           !loadedGroups.isEmpty {
            customGroups = loadedGroups
        }
        ensureAllSessionGroupsRegistered()
    }

    func save() {
        guard !inMemoryOnly else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(sessions) {
            try? data.write(to: storeURL, options: .atomic)
        }
        if let gData = try? JSONEncoder().encode(customGroups) {
            try? gData.write(to: groupsURL, options: .atomic)
        }
    }

    var allGroups: [String] {
        var result = customGroups
        for s in sessions {
            if !s.group.isEmpty && !result.contains(s.group) {
                result.append(s.group)
            }
        }
        return result
    }

    var allTagsWithCounts: [(tag: String, count: Int)] {
        var counts: [String: Int] = [:]
        for s in sessions {
            for t in s.tags where !t.isEmpty {
                counts[t, default: 0] += 1
            }
        }
        return counts
            .map { (tag: $0.key, count: $0.value) }
            .sorted { a, b in
                if a.count != b.count { return a.count > b.count }
                return a.tag.localizedCaseInsensitiveCompare(b.tag) == .orderedAscending
            }
    }

    func addGroup(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !customGroups.contains(trimmed) else { return }
        customGroups.append(trimmed)
        save()
    }

    func removeGroup(_ name: String) {
        guard name != "工作" else { return }
        customGroups.removeAll { $0 == name }
        for idx in sessions.indices where sessions[idx].group == name {
            sessions[idx].group = "工作"
        }
        save()
    }

    func upsertManual(_ session: AgentSession) {
        if let idx = sessions.firstIndex(where: { $0.id == session.id }) {
            sessions[idx] = session
        } else {
            sessions.insert(session, at: 0)
        }
        ensureAllSessionGroupsRegistered()
        save()
    }

    func updateSession(_ updated: AgentSession) {
        guard let idx = sessions.firstIndex(where: { $0.id == updated.id }) else { return }
        sessions[idx] = updated
        ensureAllSessionGroupsRegistered()
        save()
    }

    func deleteSession(id: UUID) {
        sessions.removeAll { $0.id == id }
        liveOpenSessionIds.remove(id)
        save()
    }

    func toggleFavorite(id: UUID) {
        guard let idx = sessions.firstIndex(where: { $0.id == id }) else { return }
        sessions[idx].isFavorite.toggle()
        save()
    }

    func recordOpened(id: UUID, newTty: String? = nil) {
        guard let idx = sessions.firstIndex(where: { $0.id == id }) else { return }
        sessions[idx].openCount += 1
        sessions[idx].lastOpenedAt = Date()
        if let tty = newTty, !tty.isEmpty {
            sessions[idx].lastTty = tty
            sessions[idx].lastApp = "Terminal"
            liveOpenSessionIds.insert(id)
        }
        save()
    }

    /// Upserts an AI agent session triggered from a CLI lifecycle hook (SessionStart / UserPromptSubmit / Stop / Notification).
    @discardableResult
    func recordHookEvent(
        source: String,
        event: String,
        externalSessionId: String?,
        title: String?,
        message: String?,
        cwd: String?,
        tty: String?,
        app: String?,
        terminalId: String?,
        projectId: String?,
        projectName: String?,
        modelName: String?
    ) -> AgentSession? {
        let agent = AgentKind.from(source: source)
        let cleanSid = externalSessionId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let normalizedTty = Self.normalizeTTY(tty)
        let eventLower = event.lowercased()
        let isTurnEvent = ["stop", "done", "completed", "prompt", "user_prompt", "userpromptsubmit", "afteragent"].contains(eventLower)

        // Skip generic/non-agent sources unless they provided an explicit sessionId
        if case .custom = agent, cleanSid.isEmpty {
            return nil
        }

        // 1. Find existing session by (agent + externalSessionId), or fallback to matching live terminalId/tty
        var matchIndex: Int? = nil
        if !cleanSid.isEmpty {
            matchIndex = sessions.firstIndex { $0.agent == agent && $0.externalSessionId == cleanSid }
        }
        if matchIndex == nil, let tid = terminalId, !tid.isEmpty {
            matchIndex = sessions.firstIndex { $0.agent == agent && $0.lastNeonSVNTerminalId == tid }
        }
        if matchIndex == nil, let normTty = normalizedTty {
            matchIndex = sessions.firstIndex {
                $0.agent == agent && Self.normalizeTTY($0.lastTty) == normTty && ($0.cwd == cwd || cwd == nil)
            }
        }

        let now = Date()
        if let idx = matchIndex {
            sessions[idx].lastActiveAt = now
            if !cleanSid.isEmpty && sessions[idx].externalSessionId.isEmpty {
                sessions[idx].externalSessionId = cleanSid
            }
            if let cwd, !cwd.isEmpty {
                sessions[idx].cwd = cwd
            }
            if let modelName, !modelName.isEmpty {
                sessions[idx].modelName = modelName
            }
            if let msg = message?.trimmingCharacters(in: .whitespacesAndNewlines), !msg.isEmpty {
                sessions[idx].lastMessagePreview = msg
                // Upgrade generic initial title if we now have a meaningful prompt/title
                if Self.isGenericTitle(sessions[idx].title), let betterTitle = Self.makeTitle(title: title, message: msg, cwd: cwd, agent: agent) {
                    sessions[idx].title = betterTitle
                }
            }
            if isTurnEvent {
                sessions[idx].turnCount += 1
            }
            if let app, !app.isEmpty {
                sessions[idx].lastApp = app
            } else if normalizedTty != nil {
                sessions[idx].lastApp = "Terminal"
            }
            if let normTty = normalizedTty {
                sessions[idx].lastTty = normTty
            }
            if let tid = terminalId, !tid.isEmpty {
                sessions[idx].lastNeonSVNTerminalId = tid
                sessions[idx].lastApp = "NeonSVN"
            }
            if let pid = projectId, !pid.isEmpty {
                sessions[idx].lastNeonSVNProjectId = pid
            }
            liveOpenSessionIds.insert(sessions[idx].id)
            save()
            return sessions[idx]
        }

        // Create new managed AI agent session
        let folderTag = cwd.flatMap { path -> String? in
            let name = (path as NSString).lastPathComponent
            return (name.isEmpty || name == "/") ? nil : name
        }
        let resolvedTitle = Self.makeTitle(title: title, message: message, cwd: cwd, agent: agent)
            ?? "\(agent.displayName) 会话"

        var initialTags: [String] = []
        if let folderTag { initialTags.append(folderTag) }
        if let projectName, !projectName.isEmpty, !initialTags.contains(projectName) {
            initialTags.append(projectName)
        }

        let created = AgentSession(
            agent: agent,
            externalSessionId: cleanSid,
            title: resolvedTitle,
            icon: agent.defaultIcon,
            tags: initialTags,
            group: "工作",
            isFavorite: false,
            cwd: cwd,
            lastMessagePreview: message,
            modelName: modelName,
            turnCount: isTurnEvent ? 1 : 0,
            openCount: 1,
            createdAt: now,
            lastActiveAt: now,
            lastOpenedAt: now,
            lastApp: (terminalId != nil && !(terminalId ?? "").isEmpty) ? "NeonSVN" : (normalizedTty != nil ? "Terminal" : app),
            lastTty: normalizedTty,
            lastTerminalWindowTitle: nil,
            lastNeonSVNTerminalId: terminalId,
            lastNeonSVNProjectId: projectId
        )
        sessions.insert(created, at: 0)
        liveOpenSessionIds.insert(created.id)
        save()
        return created
    }

    /// Checks which managed AgentSessions are currently live/open in Terminal.app or NeonSVN.
    func refreshLiveStatus() async {
        let openInfo = await AgentSessionLauncher.shared.snapshotLiveOpenTerminals()
        var liveIds = Set<UUID>()

        for session in sessions {
            if AgentSessionLauncher.shared.findLiveMatch(for: session, in: openInfo) != nil {
                liveIds.insert(session.id)
            }
        }
        liveOpenSessionIds = liveIds
    }

    /// Scans existing Codex (`~/.codex/sessions`) and Antigravity (`agy conversations list`) history and merges them cleanly.
    func importExistingSessions() async {
        guard !isImporting else { return }
        isImporting = true
        statusMessage = "正在扫描 Codex 与 Antigravity 历史会话…"
        defer { isImporting = false }

        async let codexList = Self.scanCodexSessions(limit: 80)
        async let agyList = Self.scanAntigravitySessions(limit: 80)
        let (codexSessions, agySessions) = await (codexList, agyList)

        var addedCount = 0
        var updatedCount = 0

        for incoming in (codexSessions + agySessions) {
            guard !incoming.externalSessionId.isEmpty else { continue }
            if let idx = sessions.firstIndex(where: { $0.agent == incoming.agent && $0.externalSessionId == incoming.externalSessionId }) {
                // Preserve user's custom title, icon, tags, group, favorite! Only refresh counts/timestamps/cwd if newer.
                if incoming.turnCount > sessions[idx].turnCount {
                    sessions[idx].turnCount = incoming.turnCount
                }
                if incoming.lastActiveAt > sessions[idx].lastActiveAt {
                    sessions[idx].lastActiveAt = incoming.lastActiveAt
                }
                if (sessions[idx].cwd == nil || sessions[idx].cwd?.isEmpty == true), let cwd = incoming.cwd {
                    sessions[idx].cwd = cwd
                }
                if (sessions[idx].lastMessagePreview == nil || sessions[idx].lastMessagePreview?.isEmpty == true),
                   let preview = incoming.lastMessagePreview {
                    sessions[idx].lastMessagePreview = preview
                }
                updatedCount += 1
            } else {
                sessions.append(incoming)
                addedCount += 1
            }
        }

        ensureAllSessionGroupsRegistered()
        save()
        await refreshLiveStatus()
        statusMessage = "扫描完成：新增 \(addedCount) 个会话，同步 \(updatedCount) 个已有会话"
    }

    private func ensureAllSessionGroupsRegistered() {
        for s in sessions where !s.group.isEmpty {
            if !customGroups.contains(s.group) {
                customGroups.append(s.group)
            }
        }
    }

    private static func normalizeTTY(_ tty: String?) -> String? {
        guard let raw = tty?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty, raw != "??", raw != "not a tty" else { return nil }
        return raw.hasPrefix("/dev/") ? raw : "/dev/\(raw)"
    }

    private static func isGenericTitle(_ title: String) -> Bool {
        title.hasSuffix(" 会话") || title == "(untitled)" || title.isEmpty
    }

    private static func makeTitle(title: String?, message: String?, cwd: String?, agent: AgentKind) -> String? {
        if let t = title?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty, t != "(untitled)" {
            return ContextCaptureService.truncate(t, limit: 42)
        }
        if let m = message?.trimmingCharacters(in: .whitespacesAndNewlines), !m.isEmpty {
            let firstLine = m.components(separatedBy: .newlines).first?.trimmingCharacters(in: .whitespaces) ?? m
            if !firstLine.isEmpty {
                return ContextCaptureService.truncate(firstLine, limit: 42)
            }
        }
        if let cwd, !cwd.isEmpty {
            let folder = (cwd as NSString).lastPathComponent
            if !folder.isEmpty && folder != "/" {
                return "\(agent.displayName) · \(folder)"
            }
        }
        return nil
    }

    // MARK: - Historical Scanners

    private struct ImportedSessionDTO: Decodable {
        var agent: String
        var externalSessionId: String
        var title: String
        var cwd: String?
        var preview: String?
        var turnCount: Int
        var createdAt: Double
        var lastActiveAt: Double
    }

    private nonisolated static func scanCodexSessions(limit: Int) async -> [AgentSession] {
        let script = """
        import glob, json, os, sys
        from datetime import datetime

        root = os.path.expanduser("~/.codex/sessions")
        limit = int(sys.argv[1])
        if not os.path.isdir(root):
            print("[]")
            sys.exit(0)

        files = []
        for dirpath, _, filenames in os.walk(root):
            for fn in filenames:
                if fn.endswith(".jsonl"):
                    full = os.path.join(dirpath, fn)
                    try:
                        mtime = os.path.getmtime(full)
                        files.append((mtime, full))
                    except OSError:
                        pass

        files.sort(key=lambda x: x[0], reverse=True)
        out = []
        for mtime, path in files[:limit]:
            sid = ""
            cwd = ""
            created_ts = mtime
            turns = 0
            first_user = ""
            try:
                with open(path, "r", encoding="utf-8", errors="ignore") as f:
                    for idx, line in enumerate(f):
                        if idx > 800:
                            break
                        try:
                            d = json.loads(line)
                        except Exception:
                            continue
                        t = d.get("type")
                        pl = d.get("payload") if isinstance(d.get("payload"), dict) else {}
                        if t == "session_meta":
                            sid = pl.get("id") or pl.get("session_id") or sid
                            cwd = pl.get("cwd") or cwd
                            ts = pl.get("timestamp") or d.get("timestamp")
                            if isinstance(ts, str):
                                try:
                                    created_ts = datetime.fromisoformat(ts.replace("Z", "+00:00")).timestamp()
                                except Exception:
                                    pass
                        elif t == "event_msg" and pl.get("type") in ("task_started", "user_message"):
                            turns += 1
                        elif t == "response_item" and pl.get("role") == "user" and not first_user:
                            for item in pl.get("content", []):
                                if isinstance(item, dict) and item.get("type") == "input_text":
                                    txt = (item.get("text") or "").strip()
                                    if txt and not txt.startswith("<"):
                                        first_user = txt.splitlines()[0].strip()[:80]
                                        break
            except OSError:
                continue
            if not sid:
                continue
            folder = os.path.basename(cwd.rstrip("/")) if cwd else ""
            title = first_user or (f"Codex · {folder}" if folder else sid[:12])
            out.append({
                "agent": "codex",
                "externalSessionId": sid,
                "title": title[:46],
                "cwd": cwd or None,
                "preview": first_user or None,
                "turnCount": max(1, turns),
                "createdAt": created_ts,
                "lastActiveAt": mtime
            })
        print(json.dumps(out, ensure_ascii=False))
        """

        let raw = await ShellInspector.run(executable: "/usr/bin/env", arguments: ["python3", "-c", script, String(limit)])
        guard let data = raw.data(using: .utf8),
              let items = try? JSONDecoder().decode([ImportedSessionDTO].self, from: data) else {
            return []
        }

        return items.map { dto in
            var tags: [String] = []
            if let cwd = dto.cwd, !cwd.isEmpty {
                let folder = (cwd as NSString).lastPathComponent
                if !folder.isEmpty && folder != "/" { tags.append(folder) }
            }
            return AgentSession(
                agent: .codex,
                externalSessionId: dto.externalSessionId,
                title: dto.title,
                icon: AgentKind.codex.defaultIcon,
                tags: tags,
                group: "工作",
                cwd: dto.cwd,
                lastMessagePreview: dto.preview,
                turnCount: dto.turnCount,
                openCount: 0,
                createdAt: Date(timeIntervalSince1970: dto.createdAt),
                lastActiveAt: Date(timeIntervalSince1970: dto.lastActiveAt)
            )
        }
    }

    private nonisolated static func scanAntigravitySessions(limit: Int) async -> [AgentSession] {
        let script = """
        import json, os, re, subprocess, sys
        from datetime import datetime

        limit = int(sys.argv[1])
        agy_bin = os.path.expanduser("~/.local/bin/agy")
        if not os.path.exists(agy_bin):
            agy_bin = "agy"

        try:
            res = subprocess.run([agy_bin, "conversations", "list"], capture_output=True, text=True, timeout=8)
            output = res.stdout or ""
        except Exception:
            print("[]")
            sys.exit(0)

        brain_root = os.path.expanduser("~/.gemini/antigravity-cli/brain")
        row_re = re.compile(r'^([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})\\s+\\S+\\s+\\S+\\s+(\\d{4}-\\d{2}-\\d{2}\\s+\\d{2}:\\d{2})\\s+(\\S+)\\s+(.*)$')
        out = []

        for line in output.splitlines():
            m = row_re.match(line.strip())
            if not m:
                continue
            cid, mod_str, status, title = m.groups()
            title = title.strip()
            if title == "(untitled)":
                title = f"Antigravity · {cid[:8]}"
            try:
                dt = datetime.strptime(mod_str, "%Y-%m-%d %H:%M").timestamp()
            except Exception:
                dt = datetime.now().timestamp()

            cwd = None
            turns = 1
            created_ts = dt
            transcript = os.path.join(brain_root, cid, ".system_generated", "logs", "transcript.jsonl")
            if os.path.isfile(transcript):
                try:
                    created_ts = min(dt, os.path.getctime(transcript))
                    with open(transcript, "r", encoding="utf-8", errors="ignore") as tf:
                        user_turns = 0
                        for idx, tline in enumerate(tf):
                            if idx > 500:
                                break
                            if '"role":"user"' in tline or '"USER_REQUEST"' in tline or '<USER_REQUEST>' in tline:
                                user_turns += 1
                            if not cwd:
                                pm = re.search(r'Active Workspaces:\\\\n- (/[^\\\\n"]+)', tline)
                                if pm:
                                    cwd = pm.group(1).strip()
                        if user_turns > 0:
                            turns = user_turns
                except OSError:
                    pass

            out.append({
                "agent": "antigravity",
                "externalSessionId": cid,
                "title": title[:46],
                "cwd": cwd,
                "preview": title if title != f"Antigravity · {cid[:8]}" else None,
                "turnCount": turns,
                "createdAt": created_ts,
                "lastActiveAt": dt
            })
            if len(out) >= limit:
                break

        print(json.dumps(out, ensure_ascii=False))
        """

        let raw = await ShellInspector.run(executable: "/usr/bin/env", arguments: ["python3", "-c", script, String(limit)])
        guard let data = raw.data(using: .utf8),
              let items = try? JSONDecoder().decode([ImportedSessionDTO].self, from: data) else {
            return []
        }

        return items.map { dto in
            var tags: [String] = []
            if let cwd = dto.cwd, !cwd.isEmpty {
                let folder = (cwd as NSString).lastPathComponent
                if !folder.isEmpty && folder != "/" { tags.append(folder) }
            }
            return AgentSession(
                agent: .antigravity,
                externalSessionId: dto.externalSessionId,
                title: dto.title,
                icon: AgentKind.antigravity.defaultIcon,
                tags: tags,
                group: "工作",
                cwd: dto.cwd,
                lastMessagePreview: dto.preview,
                turnCount: dto.turnCount,
                openCount: 0,
                createdAt: Date(timeIntervalSince1970: dto.createdAt),
                lastActiveAt: Date(timeIntervalSince1970: dto.lastActiveAt)
            )
        }
    }
}
