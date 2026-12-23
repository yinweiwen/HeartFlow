import AppKit
import ApplicationServices
import Foundation

enum SwitchOutcome {
    case focused(String)
    case reopened(String)
    case failed(String)
}

@MainActor
final class ContextSwitchService {
    static let shared = ContextSwitchService()

    private init() {}

    func switchTo(session: FlowSession) async -> SwitchOutcome {
        switch session.target {
        case .chromeTab(let ctx):
            return await switchToChromeTab(ctx)
        case .safariTab(let ctx):
            return await switchToSafariTab(ctx)
        case .terminalTab(let ctx):
            return await switchToTerminalTab(ctx)
        case .neonSVN(let ctx):
            return await switchToNeonSVN(ctx)
        case .genericApp(let ctx):
            return await switchToGenericApp(ctx)
        }
    }

    private func switchToChromeTab(_ ctx: ChromeTabContext) async -> SwitchOutcome {
        let escapedURL = AppleScriptRunner.escape(ctx.url)
        let normalizedURL = AppleScriptRunner.escape(
            ctx.url.replacingOccurrences(of: "/$", with: "", options: .regularExpression)
        )
        let hostPrefix: String = {
            guard let u = URL(string: ctx.url), let scheme = u.scheme, let host = u.host else { return "" }
            let portPart = u.port.map { ":\($0)" } ?? ""
            return AppleScriptRunner.escape("\(scheme)://\(host)\(portPart)\(u.path)")
        }()
        let tabIdLiteral = ctx.tabId.map(String.init) ?? "-1"

        let script = """
        tell application "Google Chrome"
            activate
            set targetTabId to \(tabIdLiteral)
            set targetUrl to "\(escapedURL)"
            set normUrl to "\(normalizedURL)"
            set pathPrefix to "\(hostPrefix)"

            -- 1. Exact tab ID match
            if targetTabId is not -1 then
                repeat with w in windows
                    set tabCount to count of tabs of w
                    repeat with i from 1 to tabCount
                        if (id of tab i of w) is targetTabId then
                            set active tab index of w to i
                            set index of w to 1
                            return "FOUND:" & (name of w)
                        end if
                    end repeat
                end repeat
            end if

            -- 2. Exact URL or normalized URL match
            repeat with w in windows
                set tabCount to count of tabs of w
                repeat with i from 1 to tabCount
                    set curUrl to URL of tab i of w
                    if curUrl is targetUrl or curUrl is normUrl or (curUrl & "/") is targetUrl then
                        set active tab index of w to i
                        set index of w to 1
                        return "FOUND:" & (name of w)
                    end if
                end repeat
            end repeat

            -- 3. Same origin + path prefix match (handles SPA query/hash changes)
            if pathPrefix is not "" then
                repeat with w in windows
                    set tabCount to count of tabs of w
                    repeat with i from 1 to tabCount
                        set curUrl to URL of tab i of w
                        if curUrl starts with pathPrefix then
                            set active tab index of w to i
                            set index of w to 1
                            return "FOUND:" & (name of w)
                        end if
                    end repeat
                end repeat
            end if

            -- 4. Fallback: tab was closed, reopen URL in Chrome
            if (count of windows) is 0 then
                make new window
                set URL of active tab of front window to targetUrl
            else
                tell front window
                    set newTab to make new tab with properties {URL:targetUrl}
                    set active tab index to (count of tabs)
                end tell
            end if
            return "REOPENED"
        end tell
        """

        do {
            let result = try await AppleScriptRunner.shared.run(script)
            if result.hasPrefix("FOUND:") {
                let winName = String(result.dropFirst("FOUND:".count))
                raiseWindowIfPossible(bundleId: "com.google.Chrome", windowTitle: winName)
                return .focused("已切换到 Chrome 标签页")
            } else if result == "REOPENED" {
                return .reopened("原标签页已关闭，已在 Chrome 中重新打开")
            }
            return .focused("已切换到 Chrome")
        } catch {
            // Last-resort fallback via macOS URL opening
            if let url = URL(string: ctx.url) {
                NSWorkspace.shared.open(url)
                return .reopened("通过系统打开链接（建议在设置中授予 Chrome 自动化权限）")
            }
            return .failed("切换 Chrome 失败：\(error.localizedDescription)")
        }
    }

    private func switchToSafariTab(_ ctx: SafariTabContext) async -> SwitchOutcome {
        let escapedURL = AppleScriptRunner.escape(ctx.url)
        let normalizedURL = AppleScriptRunner.escape(
            ctx.url.replacingOccurrences(of: "/$", with: "", options: .regularExpression)
        )
        let hostPrefix: String = {
            guard let u = URL(string: ctx.url), let scheme = u.scheme, let host = u.host else { return "" }
            let portPart = u.port.map { ":\($0)" } ?? ""
            return AppleScriptRunner.escape("\(scheme)://\(host)\(portPart)\(u.path)")
        }()
        let escapedTitle = AppleScriptRunner.escape(ctx.pageTitle)
        let windowIdLiteral = ctx.windowId.map(String.init) ?? "-1"
        let tabIndexLiteral = ctx.tabIndex.map(String.init) ?? "-1"

        let script = """
        tell application "Safari"
            activate
            set targetUrl to "\(escapedURL)"
            set normUrl to "\(normalizedURL)"
            set pathPrefix to "\(hostPrefix)"
            set targetTitle to "\(escapedTitle)"
            set targetWinId to \(windowIdLiteral)
            set targetTabIdx to \(tabIndexLiteral)

            -- 1. Exact URL or normalized URL match
            if targetUrl is not "" then
                repeat with w in windows
                    try
                        repeat with t in tabs of w
                            try
                                set curUrl to ""
                                set u to URL of t
                                if u is not missing value then set curUrl to u as text
                                if curUrl is targetUrl or curUrl is normUrl or (curUrl & "/") is targetUrl then
                                    try
                                        set miniaturized of w to false
                                    end try
                                    set current tab of w to t
                                    try
                                        set index of w to 1
                                    end try
                                    return "FOUND:" & (name of w)
                                end if
                            end try
                        end repeat
                    end try
                end repeat
            end if

            -- 2. Same origin + path prefix match (handles SPA query/hash/sub-route changes)
            if pathPrefix is not "" then
                repeat with w in windows
                    try
                        repeat with t in tabs of w
                            try
                                set curUrl to ""
                                set u to URL of t
                                if u is not missing value then set curUrl to u as text
                                if curUrl starts with pathPrefix then
                                    try
                                        set miniaturized of w to false
                                    end try
                                    set current tab of w to t
                                    try
                                        set index of w to 1
                                    end try
                                    return "FOUND:" & (name of w)
                                end if
                            end try
                        end repeat
                    end try
                end repeat
            end if

            -- 3. Page title match
            if targetTitle is not "" then
                repeat with w in windows
                    try
                        repeat with t in tabs of w
                            try
                                set curName to ""
                                set nm to name of t
                                if nm is not missing value then set curName to nm as text
                                if curName is targetTitle then
                                    try
                                        set miniaturized of w to false
                                    end try
                                    set current tab of w to t
                                    try
                                        set index of w to 1
                                    end try
                                    return "FOUND:" & (name of w)
                                end if
                            end try
                        end repeat
                    end try
                end repeat
            end if

            -- 4. Window ID + tab index fallback
            if targetWinId is not -1 and targetTabIdx is not -1 then
                repeat with w in windows
                    try
                        if (id of w) is targetWinId then
                            if targetTabIdx ≤ (count of tabs of w) then
                                try
                                    set miniaturized of w to false
                                end try
                                set current tab of w to (tab targetTabIdx of w)
                                try
                                    set index of w to 1
                                end try
                                return "FOUND:" & (name of w)
                            end if
                        end if
                    end try
                end repeat
            end if

            -- 5. Fallback: tab was closed, reopen URL in Safari
            if targetUrl is not "" then
                if (count of windows) is 0 then
                    make new document with properties {URL:targetUrl}
                else
                    tell front window
                        set newTab to make new tab with properties {URL:targetUrl}
                        set current tab to newTab
                    end tell
                end if
                return "REOPENED"
            end if

            return "NOT_FOUND"
        end tell
        """

        do {
            let result = try await AppleScriptRunner.shared.run(script)
            if result.hasPrefix("FOUND:") {
                let winName = String(result.dropFirst("FOUND:".count))
                raiseWindowIfPossible(bundleId: "com.apple.Safari", windowTitle: winName)
                return .focused("已切换到 Safari 标签页")
            } else if result == "REOPENED" {
                return .reopened("原标签页已关闭，已在 Safari 中重新打开")
            }
            return .focused("已切换到 Safari")
        } catch {
            if let url = URL(string: ctx.url), !ctx.url.isEmpty {
                NSWorkspace.shared.open(url)
                return .reopened("通过系统打开链接（建议在设置中授予 Safari 自动化权限）")
            }
            return .failed("切换 Safari 失败：\(error.localizedDescription)")
        }
    }

    private func switchToTerminalTab(_ ctx: TerminalTabContext) async -> SwitchOutcome {
        // 1. Read-only live resolution from TTY (gives up-to-date window title & cwd even if command/dir changed)
        var liveWinTitle: String?
        var liveCustomTitle: String?
        var liveCwd: String?
        var liveProcess: String?

        if let tty = ctx.tty, !tty.isEmpty {
            let live = await resolveLiveTerminalMetadata(tty: tty)
            liveWinTitle = live.windowTitle
            liveCustomTitle = live.customTitle
            let inspected = await ShellInspector.inspectTTY(tty)
            liveCwd = inspected.cwd
            liveProcess = inspected.foregroundProcess
        }

        // 2. Primary path: Native macOS AXUIElement multi-window & multi-sheet (NSWindowTabGroup) precision switching.
        //    Unlike Terminal AppleScript (which fails to switch native tab bars on merged sheets or multi-window setups),
        //    AXUIElement presses the exact AXRadioButton in the exact AXWindow and raises ONLY that window.
        if AXIsProcessTrusted() {
            if await switchTerminalViaAX(
                ctx: ctx,
                liveWindowTitle: liveWinTitle,
                liveCustomTitle: liveCustomTitle,
                liveCwd: liveCwd,
                liveProcess: liveProcess
            ) {
                return .focused("已切换到终端标签页")
            }
        }

        // 3. Fallback path: AppleScript (used if Accessibility is not granted or Terminal is closed)
        //    If TTY is stale, try finding a live TTY whose working directory matches ctx.workingDirectory.
        var fallbackTty = ctx.tty ?? ""
        if liveWinTitle == nil, let savedCwd = ctx.workingDirectory, !savedCwd.isEmpty {
            if let matchedTty = await findLiveTerminalTTYByWorkingDirectory(savedCwd, preferredProcess: ctx.foregroundProcess) {
                fallbackTty = matchedTty
            }
        }

        let escapedTty = AppleScriptRunner.escape(fallbackTty)
        let escapedCustomTitle = AppleScriptRunner.escape(ctx.customTitle ?? "")
        let escapedWinTitle = AppleScriptRunner.escape(Self.stripTerminalDimensions(ctx.windowTitle ?? ""))
        let windowIdLiteral = ctx.windowId.map(String.init) ?? "-1"
        let tabIndexLiteral = ctx.tabIndex.map(String.init) ?? "-1"
        let escapedCwd = AppleScriptRunner.escape(ctx.workingDirectory ?? "")

        let script = """
        tell application "Terminal"
            activate
            set targetTty to "\(escapedTty)"
            set targetWinId to \(windowIdLiteral)
            set targetTabIdx to \(tabIndexLiteral)
            set targetCustomTitle to "\(escapedCustomTitle)"
            set targetWinTitle to "\(escapedWinTitle)"

            -- 1. Exact TTY match
            if targetTty is not "" then
                repeat with w in windows
                    try
                        set tabList to tabs of w
                        repeat with t in tabList
                            try
                                if (tty of t) is targetTty then
                                    try
                                        set miniaturized of w to false
                                    end try
                                    try
                                        set selected tab of w to t
                                    end try
                                    try
                                        set selected of t to true
                                    end try
                                    try
                                        set frontmost of w to true
                                    end try
                                    try
                                        set index of w to 1
                                    end try
                                    set wName to ""
                                    try
                                        set wName to (name of w) as text
                                    end try
                                    return "FOUND:" & wName
                                end if
                            end try
                        end repeat
                    end try
                end repeat
            end if

            -- 2. Custom title match (skip generic default titles)
            if targetCustomTitle is not "" and targetCustomTitle is not "终端" and targetCustomTitle is not "Terminal" then
                repeat with w in windows
                    try
                        set tabList to tabs of w
                        repeat with t in tabList
                            try
                                if (custom title of t) is targetCustomTitle then
                                    try
                                        set miniaturized of w to false
                                    end try
                                    try
                                        set selected tab of w to t
                                    end try
                                    try
                                        set selected of t to true
                                    end try
                                    try
                                        set frontmost of w to true
                                    end try
                                    try
                                        set index of w to 1
                                    end try
                                    set wName to ""
                                    try
                                        set wName to (name of w) as text
                                    end try
                                    return "FOUND:" & wName
                                end if
                            end try
                        end repeat
                    end try
                end repeat
            end if

            -- 3. Window title match
            if targetWinTitle is not "" then
                repeat with w in windows
                    try
                        set wName to (name of w) as text
                        if wName contains targetWinTitle then
                            try
                                set miniaturized of w to false
                            end try
                            try
                                set frontmost of w to true
                            end try
                            try
                                set index of w to 1
                            end try
                            return "FOUND:" & wName
                        end if
                    end try
                end repeat
            end if

            -- 4. Window ID + tab index
            if targetWinId is not -1 and targetTabIdx is not -1 then
                repeat with w in windows
                    try
                        if (id of w) is targetWinId then
                            set tabList to tabs of w
                            if targetTabIdx ≤ (count of tabList) then
                                set t to item targetTabIdx of tabList
                                try
                                    set miniaturized of w to false
                                end try
                                try
                                    set selected tab of w to t
                                end try
                                try
                                    set selected of t to true
                                end try
                                try
                                    set frontmost of w to true
                                end try
                                try
                                    set index of w to 1
                                end try
                                set wName to ""
                                try
                                    set wName to (name of w) as text
                                end try
                                return "FOUND:" & wName
                            end if
                        end if
                    end try
                end repeat
            end if

            -- 5. Sheet was closed: reopen in working directory if available
            if "\(escapedCwd)" is not "" then
                do script "cd " & quoted form of "\(escapedCwd)"
                return "REOPENED"
            end if

            return "NOT_FOUND"
        end tell
        """

        do {
            let result = try await AppleScriptRunner.shared.run(script)
            if result.hasPrefix("FOUND:") {
                if !AXIsProcessTrusted() {
                    return .reopened("已切换（授予辅助功能权限可精准定位多标签/多窗口终端）")
                }
                let winName = String(result.dropFirst("FOUND:".count))
                raiseWindowIfPossible(bundleId: "com.apple.Terminal", windowTitle: winName)
                return .focused("已切换到终端标签页")
            } else if result == "REOPENED" {
                return .reopened("原终端已关闭，已在工作目录打开新终端")
            }
            return .failed("未找到原终端标签页（可能已关闭）")
        } catch {
            return .failed("切换终端失败：\(error.localizedDescription)")
        }
    }

    private func resolveLiveTerminalMetadata(tty: String) async -> (windowTitle: String?, customTitle: String?) {
        let sep = "<<<XL>>>"
        let escapedTty = AppleScriptRunner.escape(tty)
        let script = """
        tell application "Terminal"
            repeat with w in windows
                try
                    set tabList to tabs of w
                    repeat with t in tabList
                        try
                            if (tty of t) is "\(escapedTty)" then
                                set wName to ""
                                try
                                    set wName to (name of w) as text
                                end try
                                set ct to ""
                                try
                                    set ct to custom title of t
                                end try
                                return wName & "\(sep)" & ct
                            end if
                        end try
                    end repeat
                end try
            end repeat
            return ""
        end tell
        """
        guard let output = try? await AppleScriptRunner.shared.run(script), !output.isEmpty else {
            return (nil, nil)
        }
        let parts = output.components(separatedBy: sep)
        let winTitle = parts.first.flatMap { $0.isEmpty ? nil : $0 }
        let rawCustom = parts.count >= 2 ? parts[1] : ""
        let customTitle = (!rawCustom.isEmpty && rawCustom != "终端" && rawCustom != "Terminal") ? rawCustom : nil
        return (winTitle, customTitle)
    }

    private func findLiveTerminalTTYByWorkingDirectory(_ targetCwd: String, preferredProcess: String?) async -> String? {
        let script = """
        tell application "Terminal"
            set outList to {}
            repeat with w in windows
                try
                    repeat with t in tabs of w
                        try
                            set end of outList to (tty of t)
                        end try
                    end repeat
                end try
            end repeat
            set AppleScript's text item delimiters to linefeed
            return outList as text
        end tell
        """
        guard let output = try? await AppleScriptRunner.shared.run(script), !output.isEmpty else {
            return nil
        }
        let ttys = output.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
        var fallbackMatch: String?
        for tty in ttys {
            let info = await ShellInspector.inspectTTY(tty)
            if info.cwd == targetCwd {
                if let pref = preferredProcess, !pref.isEmpty, info.foregroundProcess == pref {
                    return tty
                }
                if fallbackMatch == nil {
                    fallbackMatch = tty
                }
            }
        }
        return fallbackMatch
    }

    private struct TerminalAXCandidate {
        let window: AXUIElement
        let tabButton: AXUIElement?
        let tabIndex: Int? // 1-based inside AXTabGroup
        let title: String
        let isStandalone: Bool
    }

    private func switchTerminalViaAX(
        ctx: TerminalTabContext,
        liveWindowTitle: String?,
        liveCustomTitle: String?,
        liveCwd: String?,
        liveProcess: String?
    ) async -> Bool {
        guard let termApp = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Terminal").first else {
            return false
        }

        let appElement = AXUIElementCreateApplication(termApp.processIdentifier)
        var winsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &winsRef) == .success,
              let windows = winsRef as? [AXUIElement], !windows.isEmpty else {
            return false
        }

        var candidates: [TerminalAXCandidate] = []
        for win in windows {
            var winTitleRef: CFTypeRef?
            AXUIElementCopyAttributeValue(win, kAXTitleAttribute as CFString, &winTitleRef)
            let winTitle = (winTitleRef as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

            var tabButtons: [(AXUIElement, String)] = []
            var childrenRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(win, kAXChildrenAttribute as CFString, &childrenRef) == .success,
               let children = childrenRef as? [AXUIElement] {
                for child in children {
                    var roleRef: CFTypeRef?
                    AXUIElementCopyAttributeValue(child, kAXRoleAttribute as CFString, &roleRef)
                    guard (roleRef as? String) == "AXTabGroup" else { continue }

                    var tgChildrenRef: CFTypeRef?
                    if AXUIElementCopyAttributeValue(child, kAXChildrenAttribute as CFString, &tgChildrenRef) == .success,
                       let tgChildren = tgChildrenRef as? [AXUIElement] {
                        for item in tgChildren {
                            var itemRoleRef: CFTypeRef?
                            AXUIElementCopyAttributeValue(item, kAXRoleAttribute as CFString, &itemRoleRef)
                            guard (itemRoleRef as? String) == "AXRadioButton" else { continue }
                            var tabTitleRef: CFTypeRef?
                            AXUIElementCopyAttributeValue(item, kAXTitleAttribute as CFString, &tabTitleRef)
                            let tabTitle = (tabTitleRef as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                            tabButtons.append((item, tabTitle))
                        }
                    }
                }
            }

            if !tabButtons.isEmpty {
                for (idx, pair) in tabButtons.enumerated() {
                    candidates.append(TerminalAXCandidate(
                        window: win,
                        tabButton: pair.0,
                        tabIndex: idx + 1,
                        title: pair.1,
                        isStandalone: false
                    ))
                }
            } else if !winTitle.isEmpty {
                candidates.append(TerminalAXCandidate(
                    window: win,
                    tabButton: nil,
                    tabIndex: nil,
                    title: winTitle,
                    isStandalone: true
                ))
            }
        }

        guard !candidates.isEmpty else { return false }

        var bestCandidate: TerminalAXCandidate?
        var bestScore = 0

        for candidate in candidates {
            let score = Self.scoreTerminalCandidate(
                candidate: candidate,
                ctx: ctx,
                liveWindowTitle: liveWindowTitle,
                liveCustomTitle: liveCustomTitle,
                liveCwd: liveCwd,
                liveProcess: liveProcess
            )
            if score > bestScore {
                bestScore = score
                bestCandidate = candidate
            }
        }

        guard let target = bestCandidate, bestScore >= 50 else {
            return false
        }

        // 1. Unminimize target window if needed
        var minRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(target.window, kAXMinimizedAttribute as CFString, &minRef) == .success,
           (minRef as? Bool) == true {
            AXUIElementSetAttributeValue(target.window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }

        // 2. Raise the target host window inside Terminal FIRST, BEFORE pressing `tabButton`.
        //    CRITICAL macOS NSWindowTabGroup detail:
        //    Each tab in a merged Terminal window is actually its own NSWindow. Pressing an AXRadioButton
        //    swaps out the old active tab's NSWindow (`target.window`) and swaps in the newly selected tab's NSWindow!
        AXUIElementSetAttributeValue(target.window, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(target.window, kAXRaiseAction as CFString)

        // 3. Switch to the exact sheet in native AXTabGroup (works for all sheets including later ones)
        var didPressTab = false
        if let tabBtn = target.tabButton {
            var valRef: CFTypeRef?
            AXUIElementCopyAttributeValue(tabBtn, kAXValueAttribute as CFString, &valRef)
            if (valRef as? Int) != 1 {
                AXUIElementPerformAction(tabBtn, kAXPressAction as CFString)
                didPressTab = true
            }
        }

        // 4. Wait briefly for NSWindowTabGroup to swap in the new tab's NSWindow, then locate the FRESH AXWindow.
        try? await Task.sleep(nanoseconds: 55_000_000)
        let activeTargetWindow: AXUIElement
        if didPressTab,
           let freshWin = Self.findFreshAXWindowForSelectedTab(appElement: appElement, expectedTabTitle: target.title) {
            activeTargetWindow = freshWin
        } else {
            activeTargetWindow = target.window
        }
        AXUIElementSetAttributeValue(activeTargetWindow, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(activeTargetWindow, kAXRaiseAction as CFString)

        // 5. Bring Terminal.app to the VERY FRONT above all other apps!
        //    CRITICAL macOS 14+/27 detail: `NSRunningApplication.activate()` is silently ignored by WindowServer
        //    when triggered from a non-activating floating panel. Sending an AppleEvent `activate` reliably brings
        //    Terminal.app to the frontmost foreground layer every single time.
        await bringAppToFront(termApp, appleScriptAppName: "Terminal")

        // 6. Reinforce Z-order of ONLY the fresh target window after Terminal becomes frontmost.
        try? await Task.sleep(nanoseconds: 45_000_000)
        AXUIElementSetAttributeValue(activeTargetWindow, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(activeTargetWindow, kAXRaiseAction as CFString)

        return true
    }

    /// Reliably brings a target app to the foreground on macOS 14–27 even when invoked from a non-activating NSPanel.
    private func bringAppToFront(_ app: NSRunningApplication, appleScriptAppName: String? = nil) async {
        NSApp.yieldActivation(to: app)
        app.activate()
        if let name = appleScriptAppName, !name.isEmpty {
            _ = try? await AppleScriptRunner.shared.run("tell application \"\(AppleScriptRunner.escape(name))\" to activate")
        } else if let bundleId = app.bundleIdentifier, !bundleId.isEmpty {
            _ = try? await AppleScriptRunner.shared.run("tell application id \"\(AppleScriptRunner.escape(bundleId))\" to activate")
        }
    }

    /// Re-queries Terminal's live AXWindows after an AXPress tab switch to get the NEWLY swapped-in NSWindow.
    private static func findFreshAXWindowForSelectedTab(appElement: AXUIElement, expectedTabTitle: String) -> AXUIElement? {
        var winsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &winsRef) == .success,
              let windows = winsRef as? [AXUIElement] else {
            return nil
        }

        let normExpected = stripBrailleSpinner(stripTerminalDimensions(expectedTabTitle))

        for win in windows {
            var chRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(win, kAXChildrenAttribute as CFString, &chRef) == .success,
                  let children = chRef as? [AXUIElement] else {
                continue
            }
            for child in children {
                var rRef: CFTypeRef?
                AXUIElementCopyAttributeValue(child, kAXRoleAttribute as CFString, &rRef)
                guard (rRef as? String) == "AXTabGroup" else { continue }
                var tgRef: CFTypeRef?
                guard AXUIElementCopyAttributeValue(child, kAXChildrenAttribute as CFString, &tgRef) == .success,
                      let tgChildren = tgRef as? [AXUIElement] else {
                    continue
                }
                for item in tgChildren {
                    var irRef: CFTypeRef?
                    AXUIElementCopyAttributeValue(item, kAXRoleAttribute as CFString, &irRef)
                    guard (irRef as? String) == "AXRadioButton" else { continue }
                    var valRef: CFTypeRef?
                    AXUIElementCopyAttributeValue(item, kAXValueAttribute as CFString, &valRef)
                    guard (valRef as? Int) == 1 else { continue }
                    var ttRef: CFTypeRef?
                    AXUIElementCopyAttributeValue(item, kAXTitleAttribute as CFString, &ttRef)
                    let curTitle = (ttRef as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    if curTitle == expectedTabTitle
                        || stripBrailleSpinner(stripTerminalDimensions(curTitle)) == normExpected {
                        return win
                    }
                }
            }
        }
        return nil
    }

    private static func scoreTerminalCandidate(
        candidate: TerminalAXCandidate,
        ctx: TerminalTabContext,
        liveWindowTitle: String?,
        liveCustomTitle: String?,
        liveCwd: String?,
        liveProcess: String?
    ) -> Int {
        var score = 0

        let rawTitle = candidate.title
        let strippedCandidate = stripTerminalDimensions(rawTitle)
        let normalizedCandidate = normalizeAXTitleToBasenameStyle(strippedCandidate)
        let candidateFirstSeg = firstTitleSegment(strippedCandidate)

        // 1. Live window title resolved from exact TTY right now (strongest signal, handles dynamic title changes!)
        if let liveWin = liveWindowTitle, !liveWin.isEmpty {
            let strippedLive = stripTerminalDimensions(liveWin)
            if strippedCandidate == strippedLive || normalizedCandidate == strippedLive {
                score += 140
            } else if !strippedLive.isEmpty && (normalizedCandidate.contains(strippedLive) || strippedLive.contains(normalizedCandidate)) {
                score += 90
            }
        }

        // 2. Exact saved AX tab title match
        if let savedAX = ctx.axTabTitle, !savedAX.isEmpty {
            if rawTitle == savedAX || strippedCandidate == stripTerminalDimensions(savedAX) {
                score += 110
            }
        }

        // 3. Working directory match (supports both live cwd and saved cwd!)
        let cwds = [liveCwd, ctx.workingDirectory].compactMap { $0 }.filter { !$0.isEmpty }
        var matchedCwdExact = false
        var matchedCwdBasename = false
        for cwd in cwds {
            let tilde = tildeShortenedPath(cwd)
            let base = (cwd as NSString).lastPathComponent
            if !matchedCwdExact && (candidateFirstSeg == tilde || candidateFirstSeg == cwd) {
                score += 80
                matchedCwdExact = true
            } else if !matchedCwdExact && !matchedCwdBasename && !base.isEmpty {
                if candidate.isStandalone && candidateFirstSeg == base {
                    score += 45
                    matchedCwdBasename = true
                } else if candidateFirstSeg.hasSuffix("/" + base) || candidateFirstSeg == base {
                    score += 30
                    matchedCwdBasename = true
                }
            }
        }

        // 4. Custom title match (live or saved, skipping generic defaults & Braille spinners like ⠹)
        let customTitles = [liveCustomTitle, ctx.customTitle]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .map { stripBrailleSpinner($0) }
            .filter { !$0.isEmpty && $0 != "终端" && $0 != "Terminal" }
        let cleanCand = stripBrailleSpinner(strippedCandidate)
        for ct in Set(customTitles) {
            if cleanCand.contains(ct) {
                score += 65
                break
            }
        }

        // 5. Saved window title match
        if let savedWin = ctx.windowTitle, !savedWin.isEmpty {
            let strippedSaved = stripTerminalDimensions(savedWin)
            if strippedCandidate == strippedSaved || normalizedCandidate == strippedSaved {
                score += 55
            } else if !strippedSaved.isEmpty && normalizedCandidate.contains(strippedSaved) {
                score += 30
            }
        }

        // 6. Foreground process match (non-shell)
        let procs = [liveProcess, ctx.foregroundProcess]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty && !["zsh", "bash", "sh", "fish", "login", "-zsh", "-bash"].contains($0) }
        for proc in Set(procs) {
            if strippedCandidate.lowercased().contains(proc) {
                score += 15
                break
            }
        }

        // 7. Native tab index tie-breaker (distinguishes identical directory + process tabs)
        if let savedIdx = ctx.axTabIndex, let candIdx = candidate.tabIndex, savedIdx == candIdx, score > 0 {
            score += 12
        }

        return score
    }

    static func stripBrailleSpinner(_ title: String) -> String {
        title
            .replacingOccurrences(of: #"[\u2800-\u28FF]\s*"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func stripTerminalDimensions(_ title: String) -> String {
        title
            .replacingOccurrences(of: #"\s+[—-]\s+\d+[×x]\d+$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func firstTitleSegment(_ title: String) -> String {
        if let range = title.range(of: " — ") {
            return String(title[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Converts AXRadioButton title `"~/code/.../es2influx — agy ..."` into `"es2influx — agy ..."`
    /// so it matches AppleScript's `name of w` (stripped of dimensions) directly.
    private static func normalizeAXTitleToBasenameStyle(_ title: String) -> String {
        guard let range = title.range(of: " — ") else {
            if title.hasPrefix("~/") || title.hasPrefix("/") {
                let base = (title as NSString).lastPathComponent
                return base.isEmpty ? title : base
            }
            return title
        }
        let prefix = String(title[..<range.lowerBound])
        let rest = String(title[range.lowerBound...])
        if prefix.hasPrefix("~/") || prefix.hasPrefix("/") {
            let base = (prefix as NSString).lastPathComponent
            if !base.isEmpty {
                return base + rest
            }
        }
        return title
    }

    private static func tildeShortenedPath(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path == home { return "~" }
        if path.hasPrefix(home + "/") {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }

    private func switchToNeonSVN(_ ctx: NeonSVNContext) async -> SwitchOutcome {
        // 1. Bring NeonSVN app to the front (or launch it if closed)
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: "com.neonsvn.app").first {
            await bringAppToFront(running)
        } else if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.neonsvn.app") {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            _ = try? await NSWorkspace.shared.openApplication(at: appURL, configuration: config)
            try? await Task.sleep(nanoseconds: 700_000_000)
        } else {
            let fallbackURL = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".minimax-agent-cn/projects/NeonSVN/dist/NeonSVN-darwin-arm64/NeonSVN.app")
            if FileManager.default.fileExists(atPath: fallbackURL.path) {
                let config = NSWorkspace.OpenConfiguration()
                config.activates = true
                _ = try? await NSWorkspace.shared.openApplication(at: fallbackURL, configuration: config)
                try? await Task.sleep(nanoseconds: 700_000_000)
            }
        }

        // 2. Ask NeonSVN's local bridge to switch directly to the exact project + view + embedded terminal tab
        guard let url = URL(string: "http://127.0.0.1:47891/api/xinliu/focus") else {
            return .focused("已切换到 NeonSVN")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 2.0
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = ["view": ctx.view]
        if let pid = ctx.projectId { body["projectId"] = pid }
        if let tid = ctx.terminalId { body["terminalId"] = tid }
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)

        do {
            let (_, response) = try await URLSession.shared.data(for: req)
            if let http = response as? HTTPURLResponse, http.statusCode == 200 {
                return .focused("已切换到 NeonSVN")
            }
            return .focused("已激活 NeonSVN")
        } catch {
            return .focused("已激活 NeonSVN（请确保运行的是最新版 NeonSVN）")
        }
    }

    private func switchToGenericApp(_ ctx: GenericAppContext) async -> SwitchOutcome {
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: ctx.bundleIdentifier).first {
            await bringAppToFront(running)
            if let title = ctx.windowTitle, !title.isEmpty, AXIsProcessTrusted() {
                raiseWindowIfPossible(bundleId: ctx.bundleIdentifier, windowTitle: title)
            }
            return .focused("已切换到 \(ctx.appName)")
        }

        if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: ctx.bundleIdentifier) {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            do {
                try await NSWorkspace.shared.openApplication(at: appURL, configuration: config)
                return .reopened("已启动 \(ctx.appName)")
            } catch {
                return .failed("启动 \(ctx.appName) 失败：\(error.localizedDescription)")
            }
        }
        return .failed("找不到应用：\(ctx.appName)")
    }

    /// Uses macOS Accessibility API (when granted) to raise ONLY the exact matching window across Spaces / multi-window apps.
    private func raiseWindowIfPossible(bundleId: String, windowTitle: String) {
        guard AXIsProcessTrusted(),
              !windowTitle.isEmpty,
              let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).first else {
            return
        }
        app.activate()
        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        var windowsValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &windowsValue) == .success,
              let windows = windowsValue as? [AXUIElement] else {
            return
        }

        var fallbackMatch: AXUIElement?
        for win in windows {
            var titleRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(win, kAXTitleAttribute as CFString, &titleRef) == .success,
                  let title = titleRef as? String else {
                continue
            }
            if title == windowTitle {
                unminimizeAndRaise(win)
                return
            }
            if fallbackMatch == nil && (title.contains(windowTitle) || windowTitle.contains(title)) {
                fallbackMatch = win
            }
        }

        if let match = fallbackMatch {
            unminimizeAndRaise(match)
        }
    }

    private func unminimizeAndRaise(_ win: AXUIElement) {
        var minRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(win, kAXMinimizedAttribute as CFString, &minRef) == .success,
           (minRef as? Bool) == true {
            AXUIElementSetAttributeValue(win, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }
        AXUIElementSetAttributeValue(win, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(win, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(win, kAXRaiseAction as CFString)
    }
}
