import SwiftUI

/// 列宽常量（供表头与行对齐复用）。
enum RepoColumns {
    static let typeWidth: CGFloat = 40
    static let revisionWidth: CGFloat = 50
    static let authorWidth: CGFloat = 90
    static let dateWidth: CGFloat = 130
    static let sizeWidth: CGFloat = 70
    static let nameMinWidth: CGFloat = 160
    static let indentStep: CGFloat = 16
}

/// 展平后的可见树行：真实节点或占位行（加载中 / 空目录）。
/// 供 `ScrollView + LazyVStack` 渲染树形区域。
struct TreeRow: Identifiable {
    let id: String
    let node: SVNNode?
    let depth: Int
    let placeholder: String?

    init(node: SVNNode?, depth: Int, placeholder: String? = nil, idSuffix: String = "") {
        if let node {
            self.id = node.id
        } else {
            self.id = "placeholder-\(idSuffix)-\(placeholder ?? "")"
        }
        self.node = node
        self.depth = depth
        self.placeholder = placeholder
    }

    var isPlaceholder: Bool { node == nil }
}

/// 通用格式化工具。
enum RepoFormatters {
    static let date: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    static let byteCount: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        return f
    }()
}

/// 树节点行：递归渲染目录的子节点（懒加载展开）。
///
/// 行内交互：单击选中、双击文件预览（svn cat）、右键菜单（复制 URL /
/// 复制相对路径 / 刷新）。目录展开时按 `expandedPaths` 决定是否渲染子行。
struct NodeRowView: View {
    @ObservedObject var viewModel: SvnRepoViewerViewModel
    let node: SVNNode
    let indentLevel: Int
    @Environment(\.openWindow) private var openWindow

    /// 上次点击时间戳，用于自行判定单击/双击（避免 SwiftUI 双击手势让单击延迟）。
    @State private var lastTapTime = Date.distantPast
    @State private var isHovering = false

    private var isSelected: Bool { viewModel.selectedNode?.id == node.id }
    private var isExpanded: Bool { viewModel.isExpanded(node.path) }

    var body: some View {
        VStack(spacing: 0) {
            row
            Divider().opacity(0.5)
        }
    }

    // MARK: - 单行

    private var row: some View {
        HStack(spacing: 6) {
            // 缩进
            Color.clear.frame(width: CGFloat(indentLevel) * RepoColumns.indentStep)

            // 展开箭头（用 onTapGesture 避免 Button 被父级手势吞掉）
            arrowArea

            // 类型图标
            Image(systemName: node.isDirectory ? "folder.fill" : "doc")
                .foregroundColor(node.isDirectory ? Color.accentColor : Color.secondary)
                .frame(width: 16)

            // 名称（占满剩余空间）
            Text(node.name)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(node.path)

            // 列信息
            Text(node.isDirectory ? "目录" : "文件")
                .frame(width: RepoColumns.typeWidth, alignment: .leading)
                .foregroundColor(.secondary)
            Text(verbatim: node.revision > 0 ? "\(node.revision)" : "—")
                .frame(width: RepoColumns.revisionWidth, alignment: .trailing)
                .foregroundColor(.secondary)
            Text(node.author)
                .lineLimit(1)
                .frame(width: RepoColumns.authorWidth, alignment: .leading)
                .foregroundColor(.secondary)
            Text(RepoFormatters.date.string(from: node.date))
                .frame(width: RepoColumns.dateWidth, alignment: .leading)
                .foregroundColor(.secondary)
            Text(node.size.map(RepoFormatters.byteCount.string(fromByteCount:)) ?? "—")
                .frame(width: RepoColumns.sizeWidth, alignment: .trailing)
                .foregroundColor(.secondary)
        }
        .font(.system(size: 12))
        .padding(.vertical, 3)
        .padding(.trailing, 6)
        .background(rowBackground)
        .onHover { hovering in
            isHovering = hovering
        }
        // 单击 = 立即选中；两次快速点击 = 展开目录 / 预览文件。
        // 用时间戳自判双击，避免 SwiftUI 的 count:2 手势让单击等待判定窗口产生延迟。
        .onTapGesture {
            handleTap()
        }
        .contextMenu { contextMenu }
    }

    /// 行背景：选中 > hover > 默认。
    private var rowBackground: Color {
        if isSelected { return Color.accentColor.opacity(0.18) }
        if isHovering { return Color.accentColor.opacity(0.06) }
        return Color.clear
    }

    private func handleTap() {
        let now = Date()
        if now.timeIntervalSince(lastTapTime) < 0.3 {
            lastTapTime = .distantPast
            doubleClickAction()
        } else {
            lastTapTime = now
            viewModel.select(node)
        }
    }

    /// 展开箭头区域。用单独的 `onTapGesture` 避免与行的单/双击手势冲突。
    private var arrowArea: some View {
        Image(systemName: node.isDirectory
              ? (isExpanded ? "chevron.down" : "chevron.right")
              : "chevron.right")
            .font(.system(size: 9, weight: .semibold))
            .foregroundColor(node.isDirectory ? Color.secondary : Color.clear)
            .frame(width: 12, height: 14)
            .contentShape(Rectangle())
            .onTapGesture {
                if node.isDirectory {
                    viewModel.toggleExpansion(of: node)
                }
            }
            .help(node.isDirectory ? (isExpanded ? "收起" : "展开") : "")
    }

    private func doubleClickAction() {
        if node.isDirectory {
            viewModel.toggleExpansion(of: node)
        } else {
            viewModel.preview(node: node)
        }
    }

    // MARK: - 右键菜单

    @ViewBuilder
    private var contextMenu: some View {
        Button("复制 SVN URL") { viewModel.copyURL(of: node) }
        Button("复制相对路径") { viewModel.copyRelativePath(of: node) }
        Divider()
        Button("Show Log") {
            viewModel.showLog(node: node)
            openWindow(id: "logWindow")
        }
        .help("查看该路径（含子目录）的提交日志")
        Divider()
        if node.isDirectory {
            Button("刷新此目录") { viewModel.forceRefresh(node.path) }
        } else {
            Button("预览内容（svn cat）") { viewModel.preview(node: node) }
            Button("下载文件…") {
                viewModel.download(path: node.path, fileName: node.name)
            }
        }
    }
}

/// 表头行（与 NodeRowView 的列宽对齐）。
struct NodeHeaderView: View {
    var body: some View {
        HStack(spacing: 6) {
            // 仅作水平占位。必须限制高度，否则 Color 会接收 VStack 的可用高度，
            // 进而把整个表头异常撑高。
            Color.clear.frame(width: RepoColumns.indentStep + 12 + 16, height: 1) // 缩进+箭头+图标
            Text("名称")
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("类型")
                .frame(width: RepoColumns.typeWidth, alignment: .leading)
            Text("版本")
                .frame(width: RepoColumns.revisionWidth, alignment: .trailing)
            Text("作者")
                .frame(width: RepoColumns.authorWidth, alignment: .leading)
            Text("提交时间")
                .frame(width: RepoColumns.dateWidth, alignment: .leading)
            Text("大小")
                .frame(width: RepoColumns.sizeWidth, alignment: .trailing)
        }
        .font(.system(size: 11, weight: .semibold))
        .foregroundColor(.secondary)
        .padding(.vertical, 2)
        .padding(.trailing, 6)
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.8))
    }
}
