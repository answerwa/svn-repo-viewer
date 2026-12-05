import SwiftUI

/// 提交日志窗口（Show Log）。
///
/// 仿 TortoiseSVN 布局，上下两个分区：
/// - 上区：每条 commit 单行展示（版本号、作者、日期、提交信息），点击选中。
/// - 下区：展示选中 commit 涉及的文件变更列表（动作 + 路径）。
struct LogWindowView: View {
    @EnvironmentObject var viewModel: SvnRepoViewerViewModel
    @State private var selectedEntryID: Int?
    @State private var selectedChangePath: SVNLogPath?

    /// 根据选中的 revision 反查当前日志条目。
    private var selectedEntry: SVNLogEntry? {
        viewModel.logEntries.first { $0.revision == selectedEntryID }
    }

    var body: some View {
        VStack(spacing: 0) {
            headerView
            Divider()
            VSplitView {
                commitList
                    .frame(minHeight: 60)
                changeList
                    .frame(minHeight: 100)
            }
            Divider()
            statusBar
        }
        .frame(minWidth: 640, minHeight: 400)
        .background(Color(nsColor: .windowBackgroundColor))
        // 切换/刷新日志后清空选中，避免指向已不存在的条目。
        // 分页追加（logGeneration 不变）不清空选中。
        .onChange(of: viewModel.logGeneration) { _ in
            selectedEntryID = nil
            selectedChangePath = nil
        }
        .onChange(of: selectedEntryID) { _ in
            selectedChangePath = nil
        }
    }

    // MARK: - 标题栏

    private var headerView: some View {
        HStack(spacing: 8) {
            Image(systemName: "clock.arrow.circlepath")
                .foregroundColor(.accentColor)
            VStack(alignment: .leading, spacing: 1) {
                Text("SVN Log")
                    .font(.headline)
                if let name = viewModel.logNodeName, let path = viewModel.logNodePath {
                    Text("\(name)  ·  \(path)")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer()

            Button {
                viewModel.reloadLog()
            } label: {
                Label("刷新", systemImage: "arrow.clockwise")
            }
            .help("重新拉取日志")
            .disabled(viewModel.isLogLoading)
        }
        .padding(10)
    }

    // MARK: - 上区：commit 列表（分页加载，滚动到底部时自动拉取更多）

    private var commitList: some View {
        Group {
            if viewModel.isLogLoading {
                VStack(spacing: 8) {
                    Spacer()
                    ProgressView()
                        .controlSize(.large)
                    Text("正在加载日志…")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else if viewModel.logEntries.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "tray")
                        .font(.system(size: 32))
                        .foregroundColor(.secondary)
                    Text("暂无日志记录")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(viewModel.logEntries) { entry in
                            LogEntryRow(entry: entry, isSelected: selectedEntryID == entry.revision)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    selectedEntryID = entry.revision
                                }
                                .contextMenu {
                                    let path = viewModel.logNodePath ?? "/"
                                    Button("复制 URL") {
                                        viewModel.copyURL(path: path, withRevision: nil)
                                    }
                                    Button("复制 URL（带版本）") {
                                        viewModel.copyURL(path: path, withRevision: entry.revision)
                                    }
                                }
                            Divider().padding(.leading, 12)
                        }

                        // 底部加载更多触发器
                        if viewModel.logHasMore {
                            logLoadMoreView
                                .onAppear {
                                    viewModel.loadMoreLog()
                                }
                        }
                    }
                    .padding(.vertical, 4)
                }
                .background(Color(nsColor: .textBackgroundColor))
            }
        }
    }

    /// 底部「加载更多」指示器。
    private var logLoadMoreView: some View {
        HStack(spacing: 6) {
            if viewModel.isLogLoadingMore {
                ProgressView()
                    .controlSize(.small)
                Text("正在加载更早记录…")
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else {
                Image(systemName: "arrow.up.to.line")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Text("滚动加载更多")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
    }

    // MARK: - 下区：选中 commit 的变更文件列表

    private var changeList: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                Text("变更文件")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.secondary)
                if let entry = selectedEntry {
                    Text(verbatim: "· r\(entry.revision)")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
                if let entry = selectedEntry {
                    Text("\(entry.paths.count) 个")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)

            Divider()

            if let entry = selectedEntry {
                if entry.paths.isEmpty {
                    emptyText("该提交没有变更文件")
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(entry.paths) { path in
                                ChangeRow(path: path, isSelected: selectedChangePath?.id == path.id)
                                    .contentShape(Rectangle())
                                    .onTapGesture { selectedChangePath = path }
                                    .contextMenu {
                                        if path.kind == "file" {
                                            Button("预览文件（此版本）") {
                                                viewModel.preview(path: path.path, fileName: URL(fileURLWithPath: path.path).lastPathComponent, revision: entry.revision)
                                            }
                                            Button("下载文件…") {
                                                viewModel.download(path: path.path, fileName: URL(fileURLWithPath: path.path).lastPathComponent, revision: entry.revision)
                                            }
                                            Divider()
                                        }
                                        Button("复制 URL") {
                                            viewModel.copyURL(path: path.path, withRevision: nil)
                                        }
                                        Button("复制 URL（带版本）") {
                                            viewModel.copyURL(path: path.path, withRevision: entry.revision)
                                        }
                                    }
                                Divider().padding(.leading, 12)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .background(Color(nsColor: .textBackgroundColor))
                }
            } else {
                emptyText("点击上方一条提交，查看其变更文件")
            }
        }
    }

    /// 下区的占位提示。
    private func emptyText(_ text: String) -> some View {
        VStack(spacing: 6) {
            Spacer()
            Image(systemName: "list.bullet.rectangle")
                .font(.system(size: 24))
                .foregroundColor(.secondary)
            Text(text)
                .font(.caption)
                .foregroundColor(.secondary)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - 状态栏

    private var statusBar: some View {
        HStack(spacing: 16) {
            Text("已加载 \(viewModel.logEntries.count) 条记录")
                .font(.caption)
                .foregroundColor(.secondary)
            if viewModel.logHasMore {
                Text("滚动加载更早记录")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Spacer()
            if let path = viewModel.logNodePath {
                Text(path)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
    }
}

// MARK: - commit 单行

/// 上区的一条提交：版本号、作者、日期、提交信息，单行展示。
struct LogEntryRow: View {
    let entry: SVNLogEntry
    let isSelected: Bool

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    var body: some View {
        HStack(spacing: 8) {
            // 版本号 badge
            Text(verbatim: "r\(entry.revision)")
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundColor(.white)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.accentColor)
                .cornerRadius(4)
                .frame(width: 78, alignment: .leading)

            // 作者
            Text(entry.author)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(.primary)
                .lineLimit(1)
                .frame(width: 90, alignment: .leading)

            // 日期
            Text(Self.dateFormatter.string(from: entry.date))
                .font(.system(size: 11))
                .foregroundColor(.secondary)
                .lineLimit(1)
                .frame(width: 136, alignment: .leading)

            // 提交信息（单行截断）
            Text(entry.msg)
                .font(.system(size: 11))
                .foregroundColor(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)

            // 变更文件数
            if !entry.paths.isEmpty {
                Text("\(entry.paths.count)")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .frame(width: 40, alignment: .trailing)
                    .help("\(entry.paths.count) 个文件")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(isSelected ? Color.accentColor.opacity(0.18) : Color.clear)
    }
}

// MARK: - 变更文件行

/// 下区的一个变更路径：动作标签（A/M/D/R）+ 路径。单击选中高亮。
struct ChangeRow: View {
    let path: SVNLogPath
    let isSelected: Bool

    private var actionColor: Color {
        switch path.action {
        case "A": return .green
        case "M": return .orange
        case "D": return .red
        case "R": return .blue
        default: return .gray
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(path.action.isEmpty ? "?" : path.action)
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundColor(.white)
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(actionColor)
                .cornerRadius(3)
                .frame(width: 24, alignment: .center)

            Text(path.path)
                .font(.system(size: 11, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer()

            if path.kind == "dir" {
                Text("目录")
                    .font(.caption2)
                    .foregroundColor(Color(nsColor: .tertiaryLabelColor))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .background(isSelected ? Color.accentColor.opacity(0.18) : Color.clear)
    }
}
