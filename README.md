# 项目需求规范说明书：macOS 极简 SVN 仓库浏览器 (SvnRepoViewer)

> 本文档由最初的 `SubTree.md` 设计规范整理而来，随项目演进更新。
> 项目曾用名 **RepoViewer**，现更名为 **SvnRepoViewer**。

## 1. 项目背景与目标
* **背景：** 在 Windows 环境下习惯使用 TortoiseSVN 的 Repository Browser 浏览远程仓库，切换到 macOS 后发现主流工具（如 SmartSVN）在目录节点切换时频繁向远端发起请求，缺少本地缓存机制导致体验卡顿。
* **目标：** 开发一款极轻量、专注于"只读仓库浏览与缓存"的 macOS 原生 GUI 工具，1:1 复刻 TortoiseSVN Repo Browser 的流畅浏览体验。
* **核心哲学：** 零冗余依赖、轻量极速、零臃肿 SDK，聚焦单一功能。

---

## 2. 核心功能与非功能需求

### 2.1 功能需求
1. **仓库连接与鉴权：**
   - 支持输入 SVN 仓库根 URL（可指定初始路径，可选）。
   - 自动继承/复用本地已保存的 SVN 凭据配置（通过系统的 `svn` CLI 凭证链）。
2. **树形结构浏览 (Lazy Loading)：**
   - 初始连接仅拉取根目录内容展示。
   - 用户点击折叠箭头展开子目录时，异步加载并展开对应子节点。
3. **分层本地缓存机制（核心体验）：**
   - **内存层：** 采用内存 LRU Cache 缓存最近访问的目录节点结构。
   - **磁盘层：** 将遍历过的目录树元数据以 JSON 格式持久化到本地（如 `~/Library/Caches/SvnRepoViewer/<Repo_Hash>/`）。
   - **快速响应：** 凡已缓存过的路径节点，在二次展开/切换时必须做到 0 网络延迟（毫秒级展开）。
4. **手动刷新与版本查看：**
   - 支持快捷键 `Cmd+R` / `F5` 强制刷新当前选中的目录节点（绕过缓存，重新发起网络请求并更新本地缓存）。
   - 节点列表展示：名称、类型（目录/文件）、最后修改版本号 (Revision)、作者 (Author)、提交日期、文件大小。
5. **快捷辅助操作：**
   - 支持右键节点复制 SVN URL / 复制相对路径。
   - 支持双击文件调用 `svn cat` 快速预览文本内容。
   - 支持右键节点查看提交日志（Show Log）。
6. **历史记录与上级导航：**
   - 连接成功后自动记录仓库 URL 到本地历史（UserDefaults 持久化，去重置顶、上限 10 条），首页可一键重新打开。
   - 支持"上级目录"（工具栏按钮 / `Cmd+↑`）逐级提升浏览基准 URL，便于在深层目录切换时回溯到共享分支层浏览同级分支。

### 2.2 非功能与技术栈约束
* **开发与编译环境：**
  - **平台：** 仅限 macOS 环境编译与运行（依赖 Apple 原生 GUI 框架）。
  - **构建方式：** 纯 Swift Package Manager (SPM) 命令行构建，仅需 `xcode-select --install` 提供的 Command Line Tools，无需安装庞大的完整 Xcode IDE。（注意：`swift test` 需要完整 Xcode 才能加载 XCTest。）
* **运行依赖（重要）：**
  - **必须在本机安装 `svn` 命令行**：应用直接调用本地 `svn` CLI 执行 `svn list --xml <URL> --non-interactive`，不内置任何网络/SVN 库。安装方式：`brew install subversion`。未检测到 svn 时，应用首页会提示，且连接功能不可用。
  - **认证依赖 svn 凭据链**：应用以 `--non-interactive` 方式调用 svn，不会弹出交互式账号密码输入。它依赖系统已保存的 SVN 凭据（macOS 上通常存于 Keychain 与 `~/.subversion/auth/`）。若目标仓库从未在本机认证过，连接会失败并报错；需先用命令行认证一次，例如：`svn list https://<host>/<repo>`，按提示输入凭据并选择保存，之后本应用即可复用。
* **通信依赖：**
  - 直接调用本地 `svn` CLI 执行 `svn list --xml <URL> --non-interactive`。
  - 使用 Swift 内置 `XMLParser` 解析标准 XML 输出，零外部 C 动态链接库绑定。
* **持久化与依赖管理：**
  - 零第三方 SPM 依赖（无 SQLite 驱动依赖，无重型框架）。
  - 纯标准库与 Foundation / SwiftUI 实现。

---

## 3. 系统架构与数据模型设计

### 3.1 核心数据结构 (Swift)
```swift
import Foundation

struct SVNNode: Identifiable, Codable {
    var id: String { path }
    let name: String
    let path: String              // 相对路径或绝对 URL
    let isDirectory: Bool
    let revision: Int
    let author: String
    let date: Date
    let size: Int64?
    var children: [SVNNode]?      // nil 表示未加载或属于文件节点
}

struct RepoCacheKey: Hashable, Codable {
    let repoURL: String
    let revision: Int?
    let subPath: String
}
```

### 3.2 缓存与网络请求流转时序
1. **用户触发节点展开：**
   - 检查 `MemoryLRU` 缓存是否存在？
     - **HIT:** 立即返回子节点数组并渲染 UI。
     - **MISS:** 检查磁盘 JSON 缓存文件是否存在？
       - **HIT:** 读取磁盘 JSON，反序列化写回 `MemoryLRU`，立即渲染 UI。
       - **MISS:** 异步发起 `Process` 调用 `svn list --xml`。
2. **CLI 请求执行与解析：**
   - 后台线程执行 `Process`，捕获 `stdout`。
   - `XMLParser` 解析 XML 中的 `<entry>`、`<commit>`、`<author>`、`<date>`、`<size>` 字段。
   - 将解析结果打包为 `[SVNNode]`，异步写回内存 LRU 与磁盘 JSON 文件。
   - 主线程更新 ViewModel，通知 UI 展开。

---

## 4. 项目工程结构与构建指南

### 4.1 项目目录结构
```text
RepoViewer/
├── Package.swift
├── build_app.sh                       // 打包为 standalone .app 的脚本（含 ad-hoc 签名）
├── RELEASING.md                       // Homebrew Tap + Cask 发布与运维指南
├── README.md                          // 本文档
├── Sources/
│   └── SvnRepoViewer/
│       ├── Main.swift                 // App 入口
│       ├── Models/
│       │   └── SVNNode.swift          // 数据模型
│       ├── Services/
│       │   ├── SVNService.swift       // Process 调用与 XMLParser 解析
│       │   └── CacheManager.swift     // 内存 LRU + 磁盘 JSON 缓存
│       ├── ViewModels/
│       │   └── SvnRepoViewerViewModel.swift
│       └── Views/
│           ├── MainWindowView.swift   // SwiftUI 树状主窗口（连接/浏览/预览）
│           ├── NodeRowView.swift      // 节点列表行渲染
│           └── LogWindowView.swift    // Show Log 提交日志窗口
└── Tests/
    └── SvnRepoViewerTests/
        └── SVNXMLParserTests.swift
```

### 4.2 Package.swift 配置模板
```swift
// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SvnRepoViewer",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "SvnRepoViewer", targets: ["SvnRepoViewer"])
    ],
    dependencies: [],
    targets: [
        .executableTarget(
            name: "SvnRepoViewer",
            dependencies: []
        ),
        .testTarget(
            name: "SvnRepoViewerTests",
            dependencies: ["SvnRepoViewer"]
        )
    ]
)
```

### 4.3 编译与独立 `.app` 打包脚本 (`build_app.sh`)
```bash
#!/bin/bash
set -e

# 1. 编译 Release 二进制
swift build -c release

# 2. 构建 .app 目录结构
APP_NAME="SvnRepoViewer"
BUNDLE_DIR="./dist/${APP_NAME}.app/Contents"
mkdir -p "${BUNDLE_DIR}/MacOS"
mkdir -p "${BUNDLE_DIR}/Resources"

# 3. 拷贝二进制
cp .build/release/${APP_NAME} "${BUNDLE_DIR}/MacOS/"

# 4. 生成 Info.plist
cat <<EOF > "${BUNDLE_DIR}/Info.plist"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIdentifier</key>
    <string>com.local.${APP_NAME}</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
EOF

# 5. Ad-hoc 签名（Apple Silicon 直接运行所需）
codesign --force --sign - "./dist/${APP_NAME}.app"

echo "Build succeeded: ./dist/${APP_NAME}.app"
```

---

## 5. 安装与依赖速查

* **依赖 `svn` CLI：** `brew install subversion`（缺失时应用会提示，连接功能不可用）。
* **认证：** 首次访问私有仓库前，先用命令行认证一次并保存凭据：
  ```bash
  svn list https://<host>/<repo>
  ```
* **通过 Homebrew 安装本应用：**
  ```bash
  brew tap answerwa/tap
  brew trust --cask answerwa/tap/svn-repo-viewer
  brew install --cask svn-repo-viewer
  ```
  详细发布与升级流程见 [RELEASING.md](RELEASING.md)。

---

## 6. AI 工具开发实施 Prompt 建议
直接将本规范文件输入给 AI 编程助手（如 Claude Code / Cursor / Windsurf），附加指令：
> "请严格按照本文档的技术规范与约束，零第三方依赖，使用 Swift (SPM) + SwiftUI + Foundation 实现该 macOS SVN 仓库浏览器。请从 `Package.swift`、数据模型、`SVNService`（含 XML 解析）、`CacheManager`、`ViewModel` 到 `SwiftUI View` 逐步编写完整且可编译的代码。"
