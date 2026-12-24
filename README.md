# 心流 (HeartFlow)

> **面向 Vibecoding 时代的 macOS 原生上下文与 AI Agent 会话管理工具**

在多终端、多浏览器标签页、多 AI Coding Agent（Codex / Antigravity / Claude Code / Gemini CLI）并行协作的 Vibecoding 时代，**频繁切换上下文**是打断心流的最大杀手。

**心流（HeartFlow）** 是一款纯原生 **Swift / SwiftUI** 编写的轻量级 macOS 工具：
- 吸附在屏幕左右边缘的毛玻璃悬浮条，以 **「图标 + 简短描述」** 固定你当前所有的并行工作区；
- 点击即可**精准跳回上次的工作区**——不仅切应用，更精准切到 **Terminal.app 指定窗口与合并标签页（Sheet）**、**Google Chrome / Safari 指定标签页**、以及 **NeonSVN 内置终端**；
- 内置 **AI CLI 任务完成通知** 与独立的 **AI Agent 会话管理中心**，让海量多任务开发有条不紊。

---

## 界面预览

### 1. 屏幕边缘悬浮条（展开态 & 极简收缩态）

<table>
  <tr>
    <td align="center" width="58%">
      <img src="docs/screenshots/dock-expanded.png" alt="心流边缘悬浮条展开态" width="420" />
      <br />
      <sub><b>展开态</b>：图标 + 简短描述 + 分组分割线 + AI 完成呼吸灯</sub>
    </td>
    <td align="center" width="42%">
      <img src="docs/screenshots/dock-collapsed.png" alt="心流边缘悬浮条收缩态" width="290" />
      <br />
      <sub><b>收缩态</b>：自动提取文字 / 自定义 Emoji + 左上角原应用角标</sub>
    </td>
  </tr>
</table>

### 2. AI Agent 会话管理中心（Codex / Antigravity / Claude Code / Gemini CLI）

<p align="center">
  <img src="docs/screenshots/agent-manager.png" alt="AI Agent 会话管理中心" width="900" />
</p>

> 点击程序坞（Dock）中的心流图标，或悬浮条底部设置旁的入口按钮即可打开。支持自定义图标、标题、多标签 Tags、自定义分组、收藏、多维排序、全文检索、一键扫描导入历史会话，以及「已打开直接聚焦 / 未打开终端恢复」。

---

## 核心特性

### 1. 边缘吸附悬浮窄条
- **非抢焦毛玻璃面板**：基于原生 `NSPanel`（`.nonactivatingPanel`），常驻桌面与全屏空间，点击捕获或切换时不会打乱当前焦点。
- **边缘自动隐藏（贴边滑出）**：支持一键将悬浮条完全收纳隐藏到屏幕左右边缘（仅留一条 4px 微光指示条，收到 AI 完成通知自动探头高亮），鼠标贴边即平滑滑出、移开自动收回。
- **拖拽自由贴边 & 拖动排序**：拖动顶部标题区可上下调整位置或跨屏自动贴合左右边缘；直接拖动任意会话卡片即可实时调整顺序（跨过分割线自动切换分组）。
- **分组分割线（工作 / 其他）**：所有工作区同屏一览无余，「工作」与「其他」以一条极简分割线区隔，无需频繁切 Tab。
- **收缩态自定义图标 / 文字图标**：折叠为极简窄条时，自动跳过 `Codex · ` 等前缀提取标题关键词生成彩色文字图标（或右键手动切换 Emoji / 自定义文字 / 8 种主题底色），**左上角保留原应用小图标角标**，**右下角保留 AI 状态呼吸灯**。
- **全局快捷键**：
  - `⌃⌥S`：一键捕获当前活跃工作区
  - `⌃⌥1` ~ `⌃⌥9`：一键跳转第 1~9 个会话
  - 悬浮条「堆叠」图标支持直接浏览所有已打开的 Terminal.app、Safari、Chrome、NeonSVN 标签页并勾选固定。

### 2. 精准跨应用上下文切换
| 目标类型 | 精准定位策略 | 兜底能力 |
| :--- | :--- | :--- |
| **macOS Terminal.app** | 结合 `TTY` 实时标题 + 原生 `AXUIElement` 遍历全部 `AXWindow` 与 `AXTabGroup`，综合 **工作目录（`~` 路径）、自定义标题、窗口标题、前台进程、标签序号** 打分定位，精准点击合并标签页并仅置顶目标窗口 | 原终端已关闭时自动在原工作目录重开 |
| **Google Chrome** | 按 `Tab ID → 完整 URL → 同源路径前缀（适配 SPA）` 精准切回窗口与标签页 | 原标签页已关闭时自动在 Chrome 重开 |
| **Safari** | 按 `完整 URL → 同源路径前缀 → 页面标题 → 窗口 ID + Tab 序号` 精准切回窗口与标签页 | 原标签页已关闭时自动在 Safari 重开 |
| **NeonSVN** | 通过本地回环桥接（`127.0.0.1:47891`）直达指定 SVN 项目、视图与内置 PTY 终端标签页 | 自动唤起 NeonSVN 并恢复上下文 |
| **其他 macOS 应用** | 记录 Bundle ID 与窗口标题，结合辅助功能 `AXRaise` 与 AppleEvent 置顶目标窗口 | 未运行时自动启动对应应用 |

### 3. 终端 AI CLI 任务完成通知
- 内置本地回环 HTTP 服务（`http://127.0.0.1:47890/api/notify`）与 `~/.local/bin/xinliu-notify` CLI 脚本。
- 即使在 AI CLI 管道子进程中触发，也会自动沿进程树追溯所属 `Terminal.app` 的 `TTY`（或读取 NeonSVN 注入的环境变量 `XINLIU_TERMINAL_ID`），自动点亮对应卡片、播放提示音并推送 macOS 系统通知；点击卡片或横幅即直达该终端 Sheet 并清除未读。
- 在 **设置 → AI 任务通知** 中提供一键配置：
  - **Codex CLI**：写入 `~/.codex/hooks.json`（`SessionStart` + `UserPromptSubmit` + `Stop`，不覆盖 `config.toml` 原有 `notify`）
  - **Antigravity CLI (`agy`)**：写入 `~/.gemini/config/hooks.json`（`SessionStart` + `Stop`，严格输出 `{}` 符合 protojson 契约）
  - **Claude Code**：合并写入 `~/.claude/settings.json`（`Stop` + `Notification`）
  - **Gemini CLI**：合并写入 `~/.gemini/settings.json`（`AfterAgent` + `Notification`）

### 4. AI Agent 会话管理中心
- **自动纳管 + 历史导入**：通过 Codex / Antigravity / Claude Code Hooks 在创建会话与对话结束时自动登记并累计对话轮次；支持一键 **「扫描导入」** 本地已有的 `~/.codex/sessions` 与 `agy conversations list` 历史会话。
- **高效组织检索**：支持自定义图标、标题、多标签 Tags、自定义分组、收藏置顶、多维排序（最新活跃 / 对话次数 / 使用频率 / 最近进入 / 创建时间），以及关键词 / `#tag` 极速检索。
- **智能进入与聚焦**：实时探测哪些会话已在终端中运行；点击 **「聚焦」** 直接跳转至已打开的终端标签页，点击 **「进入」** 自动通过 Terminal.app 执行 `cd <dir> && codex resume <id>` / `agy --resume <id>` 恢复会话并自动绑定新 TTY。

---

## 环境要求与构建运行

- **系统要求**：macOS 14.0 (Sonoma) 及以上，已安装 Xcode Command Line Tools (`swift`)。

```bash
git clone https://github.com/yinweiwen/HeartFlow.git
cd HeartFlow
chmod +x scripts/build-app.sh scripts/xinliu-notify.sh
./scripts/build-app.sh
open "build/心流.app"
```

> 打包脚本会自动检测本机 `Apple Development` / `Developer ID Application` 证书进行签名（保证重新编译后 macOS 辅助功能与自动化权限持续有效）；若无证书则回退为 ad-hoc 签名。也可将 `build/心流.app` 拖入 `/Applications` 长期使用。

---

## 首次使用权限说明

打开悬浮条右下角 **齿轮图标 → 系统权限**：
1. **辅助功能 (Accessibility)**：用于精准切换 Terminal.app 多标签/多窗口，以及读取和置顶其他应用的指定窗口。
2. **自动化 (Automation)**：首次操作 Terminal.app / Safari / Google Chrome 时点击系统弹窗「允许」，也可在设置页一键点击测试按钮触发授权。

---

## 手动触发通知示例

除了内置的 AI CLI Hooks，任意脚本或构建任务都可以直接触发心流通知：

```bash
~/.local/bin/xinliu-notify --source custom --event done --message "构建与测试全部通过"
```

或通过本地 HTTP 接口调用：

```bash
curl -s -X POST http://127.0.0.1:47890/api/notify \
  -H 'Content-Type: application/json' \
  -d '{"source":"codex","event":"stop","message":"重构已完成","cwd":"'"$PWD"'"}'
```

---

## 项目结构

```text
├── Package.swift
├── Resources/
│   └── Info.plist
├── Sources/Xinliu/
│   ├── XinliuApp.swift                    # 应用入口、程序坞/菜单栏与窗口调度
│   ├── Models/
│   │   ├── FlowSession.swift              # 工作区会话模型、分组、文字图标提取
│   │   └── AgentSession.swift             # AI Agent 会话模型与恢复命令生成
│   ├── Services/
│   │   ├── SessionStore.swift             # 边缘会话持久化、拖动排序、通知路由
│   │   ├── AgentSessionStore.swift        # AI Agent 会话库、历史扫描与在线状态
│   │   ├── AgentSessionLauncher.swift     # 已打开聚焦 / 终端自动 resume 启动器
│   │   ├── ContextCaptureService.swift    # Chrome / Safari / Terminal / NeonSVN / 通用应用捕获
│   │   ├── ContextSwitchService.swift     # AXUIElement 多标签多窗口切换与 AppleScript 兜底
│   │   ├── NotificationServer.swift       # 本地回环 HTTP 服务与系统通知
│   │   ├── HookInstaller.swift            # Codex / Antigravity / Claude / Gemini Hook 安装器
│   │   ├── HotkeyManager.swift            # Carbon 全局快捷键 (⌃⌥S, ⌃⌥1~9)
│   │   ├── AppleScriptRunner.swift        # 线程安全 AppleScript 与进程目录探测
│   │   └── IconProvider.swift             # 应用图标与网站 Favicon 缓存
│   └── UI/
│       ├── EdgeDockPanel.swift            # 非抢焦边缘吸附悬浮 NSPanel
│       ├── EdgeDockView.swift             # 悬浮条 UI、拖动排序、自定义图标选择器
│       ├── AgentSessionManagerView.swift  # 三栏式 AI Agent 会话管理中心
│       ├── WorkspacePickerView.swift      # 已打开标签页快速勾选弹窗
│       └── SettingsView.swift             # 外观、AI Hooks 一键配置、系统权限自检
├── scripts/
│   ├── build-app.sh                       # Release 编译、图标生成、.app 打包与签名
│   └── xinliu-notify.sh                   # AI Hook 通知脚本
└── docs/screenshots/                      # README 界面预览截图
```

## License

MIT
