import SwiftUI
import AppKit

/// 主窗口。
///
/// - 未连接：连接表单（仓库 URL + 初始路径 + svn 状态提示）。
/// - 已连接：工具栏 + 树形浏览区（递归 NodeRowView）+ 底部状态栏。
/// - 双击文件：预览 sheet（svn cat 结果）。
struct MainWindowView: View {
    @EnvironmentObject var viewModel: SvnRepoViewerViewModel
    @State private var showConnectSheet = false

    var body: some View {
        Group {
            if viewModel.isConnected {
                browserView
            } else {
                connectView
            }
        }
        .frame(minWidth: 720, minHeight: 480)
        .sheet(isPresented: $viewModel.isShowingPreview) {
            PreviewSheetView(
                fileName: viewModel.previewFileName ?? "预览",
                text: viewModel.previewText ?? ""
            )
        }
        .alert(
            "错误",
            isPresented: Binding(
                get: { viewModel.errorMessage != nil },
                set: { if !$0 { viewModel.dismissError() } }
            )
        ) {
            Button("好", role: .cancel) { viewModel.dismissError() }
        } message: {
            Text(viewModel.errorMessage ?? "")
        }
        .onAppear { installF5Handler() }
    }

    // MARK: - 连接表单

    private var connectView: some View {
        VStack(spacing: 20) {
            Spacer()

            Image(systemName: "point.3.connected.trianglepath.dotted")
                .font(.system(size: 44))
                .foregroundColor(.accentColor)

            Text("SvnRepoViewer")
                .font(.largeTitle.bold())

            Text("极简 SVN 仓库浏览器")
                .font(.subheadline)
                .foregroundColor(.secondary)

            VStack(alignment: .leading, spacing: 8) {
                Text("远端仓库 URL")
                    .font(.caption)
                    .foregroundColor(.secondary)
                TextField("https://svn.example.com/repos/myproj", text: $viewModel.repoURL)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 420)
                    .onSubmit { viewModel.connect() }
            }

            HStack(spacing: 16) {
                Button("连接") {
                    viewModel.connect()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }

            svnStatusRow

            // 历史记录
            if !viewModel.historyURLs.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("最近打开的仓库")
                        .font(.caption)
                        .foregroundColor(.secondary)

                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(viewModel.historyURLs, id: \.self) { url in
                                Button {
                                    viewModel.connectToHistory(url)
                                } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: "clock.arrow.circlepath")
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                        Text(url)
                                            .font(.system(size: 12))
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Spacer()
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .background(Color(nsColor: .controlBackgroundColor).opacity(0.5))
                                .cornerRadius(4)
                            }
                        }
                    }
                    .frame(height: min(CGFloat(viewModel.historyURLs.count) * 28, 140))
                }
                .frame(width: 420)
            }

            Spacer()
            Spacer()
        }
        .padding(40)
    }

    /// svn 安装状态提示行。
    private var svnStatusRow: some View {
        Group {
            if viewModel.svnAvailable {
                Label("已检测到 svn：\(viewModel.svnBinaryPath ?? "")", systemImage: "checkmark.circle.fill")
                    .foregroundColor(.green)
            } else {
                Label("未找到 svn，请先安装：brew install subversion", systemImage: "exclamationmark.triangle.fill")
                    .foregroundColor(.orange)
            }
        }
        .font(.caption)
    }

    // MARK: - 浏览界面

    private var browserView: some View {
        VStack(spacing: 0) {
            browserToolbar
            Divider()
            NodeHeaderView()
            Divider()
            treeScrollView
            Divider()
            statusBar
        }
        .sheet(isPresented: $showConnectSheet) {
            ConnectSheetView()
        }
    }

    private var browserToolbar: some View {
        HStack(spacing: 8) {
            Button {
                viewModel.goUp()
            } label: {
                Label("上级目录", systemImage: "arrow.up")
            }
            .keyboardShortcut(.upArrow, modifiers: .command)
            .help("切换到当前仓库的上级目录（Cmd+↑）")
            .disabled(!viewModel.canGoUp)

            Button {
                showConnectSheet = true
            } label: {
                Label("重新连接", systemImage: "link")
            }
            .help("更换仓库连接")

            Spacer()

            if let node = viewModel.selectedNode {
                Text("选中：\(node.path)")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer()

            Button {
                viewModel.refreshSelected()
            } label: {
                Label("刷新", systemImage: "arrow.clockwise")
            }
            .keyboardShortcut("r", modifiers: .command)
            .help("强制刷新当前选中节点（Cmd+R）")
            .disabled(viewModel.selectedNode == nil)

            Button {
                viewModel.copyURL(of: viewModel.selectedNode!)
            } label: {
                Label("复制 URL", systemImage: "doc.on.doc")
            }
            .disabled(viewModel.selectedNode == nil)

            Button {
                viewModel.disconnect()
            } label: {
                Label("断开", systemImage: "xmark.circle")
            }
            .help("断开并返回连接表单")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
    }

    /// 树形浏览区：ScrollView + LazyVStack。
    /// 替代 List：List 在 macOS 上自带上下内边距，会导致表头与首行、末行与底部分隔线之间出现大片空白。
    private var treeScrollView: some View {
        Group {
            if viewModel.rootNodes.isEmpty {
                if viewModel.loadingPaths.contains(viewModel.rootSubPath) {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("加载根目录…")
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 40)
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "tray")
                            .font(.system(size: 28))
                            .foregroundColor(.secondary)
                        Text("目录为空，或加载失败（可尝试 Cmd+R 刷新）")
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 40)
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(viewModel.visibleRows) { row in
                            if let node = row.node {
                                NodeRowView(viewModel: viewModel, node: node, indentLevel: row.depth)
                            } else {
                                HStack(spacing: 6) {
                                    Color.clear.frame(width: CGFloat(row.depth) * RepoColumns.indentStep)
                                    Text(row.placeholder ?? "")
                                        .font(.system(size: 12))
                                        .foregroundColor(.secondary)
                                        .padding(.vertical, 5)
                                    Spacer()
                                }
                            }
                        }
                    }
                }
                .background(Color(nsColor: .textBackgroundColor))
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
    }

    private var statusBar: some View {
        HStack(spacing: 16) {
            Label("仓库：\(viewModel.repoURL)", systemImage: "server.rack")
                .lineLimit(1)
                .truncationMode(.middle)
            if let node = viewModel.selectedNode {
                Label(node.isDirectory ? "目录" : "文件", systemImage: node.isDirectory ? "folder" : "doc")
            }
            Spacer()
        }
        .font(.caption)
        .foregroundColor(.secondary)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
    }

    // MARK: - F5 强制刷新

    /// macOS 13 无 `.onKeyPress`，用本地事件监听实现 F5（keyCode 96）。
    private func installF5Handler() {
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 96 {
                viewModel.refreshSelected()
                return nil
            }
            return event
        }
    }
}

/// 重新连接表单（sheet）。
struct ConnectSheetView: View {
    @EnvironmentObject var viewModel: SvnRepoViewerViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("连接仓库")
                .font(.title2.bold())

            TextField("远端仓库 URL", text: $viewModel.repoURL)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    viewModel.disconnect()
                    viewModel.connect()
                    dismiss()
                }

            if !viewModel.svnAvailable {
                Label("未找到 svn：brew install subversion", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundColor(.orange)
            }

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("连接") {
                    viewModel.disconnect()
                    viewModel.connect()
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(24)
        .frame(width: 460)
    }
}

/// 文件预览 sheet（svn cat 结果）。
struct PreviewSheetView: View {
    let fileName: String
    let text: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label(fileName, systemImage: "doc.text")
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(12)

            Divider()

            ScrollView([.vertical, .horizontal]) {
                Text(text)
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .background(Color(nsColor: .textBackgroundColor))
        }
        .frame(minWidth: 520, minHeight: 400)
    }
}
