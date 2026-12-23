import SwiftUI

/// Popover listing currently open Chrome tabs and Terminal.app sheets for 1-click pinning.
struct WorkspacePickerView: View {
    let onPick: (FlowSession) -> Void
    let onClose: () -> Void

    @State private var neonSVNSessions: [FlowSession] = []
    @State private var terminalSessions: [FlowSession] = []
    @State private var safariSessions: [FlowSession] = []
    @State private var chromeSessions: [FlowSession] = []
    @State private var isLoading = true

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("固定已打开的工作区")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Button {
                    Task { await reload() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11))
                }
                .buttonStyle(.plain)
                .help("刷新列表")
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)

            Divider()

            if isLoading {
                HStack {
                    Spacer()
                    ProgressView()
                        .controlSize(.small)
                    Text("读取终端与 Chrome 标签页…")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.vertical, 24)
            } else if neonSVNSessions.isEmpty && terminalSessions.isEmpty && safariSessions.isEmpty && chromeSessions.isEmpty {
                VStack(spacing: 6) {
                    Text("未发现已打开的终端或浏览器标签页")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Text("请确保已打开 NeonSVN、Terminal.app、Safari 或 Google Chrome。")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 22)
                .padding(.horizontal, 12)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if !neonSVNSessions.isEmpty {
                            sectionHeader("NeonSVN 终端", systemImage: "shippingbox.fill")
                            ForEach(neonSVNSessions) { item in
                                pickerRow(item)
                            }
                        }
                        if !terminalSessions.isEmpty {
                            sectionHeader("终端 (Terminal.app)", systemImage: "terminal.fill")
                            ForEach(terminalSessions) { item in
                                pickerRow(item)
                            }
                        }
                        if !safariSessions.isEmpty {
                            sectionHeader("Safari 标签页", systemImage: "safari")
                            ForEach(safariSessions) { item in
                                pickerRow(item)
                            }
                        }
                        if !chromeSessions.isEmpty {
                            sectionHeader("Google Chrome 标签页", systemImage: "globe")
                            ForEach(chromeSessions) { item in
                                pickerRow(item)
                            }
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 10)
                }
            }
        }
        .frame(width: 300, height: 340)
        .task {
            await reload()
        }
    }

    private func sectionHeader(_ title: String, systemImage: String) -> some View {
        Label(title, systemImage: systemImage)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
            .padding(.top, 2)
    }

    private func pickerRow(_ session: FlowSession) -> some View {
        Button {
            onPick(session)
        } label: {
            HStack(spacing: 8) {
                Image(nsImage: IconProvider.shared.appIcon(for: session.target.bundleIdentifier))
                    .resizable()
                    .frame(width: 18, height: 18)

                VStack(alignment: .leading, spacing: 1) {
                    Text(session.title)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(detailText(for: session))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                Image(systemName: "plus.circle")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.accentColor)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color.primary.opacity(0.04))
            .clipShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
    }

    private func detailText(for session: FlowSession) -> String {
        switch session.target {
        case .chromeTab(let ctx):
            return ctx.url
        case .safariTab(let ctx):
            return ctx.url.isEmpty ? ctx.pageTitle : ctx.url
        case .terminalTab(let ctx):
            return ctx.workingDirectory ?? ctx.tty ?? "Terminal"
        case .neonSVN(let ctx):
            return ctx.cwd ?? ctx.projectPath ?? "NeonSVN"
        case .genericApp(let ctx):
            return ctx.windowTitle ?? ctx.appName
        }
    }

    private func reload() async {
        isLoading = true
        async let neons = ContextCaptureService.shared.listOpenNeonSVNSessions()
        async let terms = ContextCaptureService.shared.listOpenTerminalTabs()
        async let safaris = ContextCaptureService.shared.listOpenSafariTabs()
        async let chromes = ContextCaptureService.shared.listOpenChromeTabs()
        let (n, t, s, c) = await (neons, terms, safaris, chromes)
        neonSVNSessions = n
        terminalSessions = t
        safariSessions = s
        chromeSessions = c
        isLoading = false
    }
}
