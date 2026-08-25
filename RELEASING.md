# RELEASING — 发布与运维指南

SvnRepoViewer 通过 **Homebrew 自建 Tap + Cask** 分发到 macOS。

| 组件 | 位置 |
|---|---|
| 源码仓库 | https://github.com/answerwa/svn-repo-viewer |
| Tap 仓库 | https://github.com/answerwa/homebrew-tap |
| Cask 文件 | `homebrew-tap/Casks/svn-repo-viewer.rb` |

安装命令（用户侧）：

```bash
brew tap answerwa/tap
brew trust --cask answerwa/tap/svn-repo-viewer   # Homebrew 6.x 首次需信任
brew install --cask svn-repo-viewer
```

---

## 首次设置（已完成的发布基础）

- `gh auth login`（GitHub → SSH）
- `git config --global user.name/user.email`
- 源码仓库 git 化并推送：`gh repo create svn-repo-viewer --public --source . --push`
- 生成 tap：`brew tap-new answerwa/homebrew-tap`
- `.gitignore`：忽略 `.build/`、`dist/`、`.DS_Store`

## 发布新版本（核心流程）

在 `RepoViewer/` 目录执行：

```bash
# 1. 打 tag 并推送
git tag v1.1.0
git push origin v1.1.0

# 2. 构建 .app（产出 dist/SvnRepoViewer.app）
./build_app.sh

# 3. 打 zip（必须用 ditto 保留签名与权限，不能用 zip 命令）
cd dist
ditto -c -k --sequesterRsrc --keepParent SvnRepoViewer.app SvnRepoViewer-1.1.0.zip
shasum -a 256 SvnRepoViewer-1.1.0.zip   # 记下哈希
cd ..

# 4. 发布 GitHub Release，附上 zip
gh release create v1.1.0 "dist/SvnRepoViewer-1.1.0.zip" --title "SvnRepoViewer 1.1.0" --notes "…"

# 5. 更新 tap 仓库里的 cask（版本号 + sha256）
cd /opt/homebrew/Library/Taps/answerwa/homebrew-tap
#   编辑 Casks/svn-repo-viewer.rb：
#     version "1.1.0"
#     sha256 "步骤 3 记下的 64 位哈希"
git add Casks/svn-repo-viewer.rb
git commit -m "Bump svn-repo-viewer to 1.1.0"
git push
```

用户侧升级：

```bash
brew update && brew upgrade --cask svn-repo-viewer
```

## 注意事项

### 1. Homebrew 6.x 的 tap 信任机制
非官方 tap 默认被拒绝加载。**每个新用户首次安装**需显式信任：

```bash
brew trust --cask answerwa/tap/svn-repo-viewer
```

只信任这一个 cask，也可 `brew trust answerwa/tap` 信任整个 tap。

### 2. ad-hoc 签名 + Gatekeeper quarantine
当前 `.app` 为 **ad-hoc 签名、未公证**。从 GitHub 下载会带 `com.apple.quarantine` 属性，Gatekeeper 会拦截首次打开。每个用户安装后可能需要：

```bash
xattr -dr com.apple.quarantine /Applications/SvnRepoViewer.app
```

**要彻底解决**（让用户无感安装），需要 Apple Developer 账号（¥688/年）对 `.app` 做**正式签名 + 公证（notarization）**，并在 `build_app.sh` 中加入 `codesign`（开发者证书）+ `notarytool submit`。后续可做。

### 3. 仓库可见性
要让同事安装，**源码仓库和 tap 仓库都必须 public**（cask 的 url 需可匿名下载 Release zip）。仅自己用可改 private。

### 4. 命名一致性
| 场景 | 名称 |
|---|---|
| 模块/二进制/.app/窗口标题/类型 | `SvnRepoViewer` |
| GitHub 仓库/cask token/安装命令 | `svn-repo-viewer` |
| Release zip | `SvnRepoViewer-<version>.zip` |
| CFBundleIdentifier | `com.local.SvnRepoViewer` |

注意：`build_app.sh` 中 `APP_NAME="SvnRepoViewer"` 与 `com.local.${APP_NAME}` 由变量自动一致。

## 本地开发验证

```bash
swift build          # 编译
swift test           # 需完整 Xcode（仅 CommandLineTools 时 XCTest 不可用）
./build_app.sh       # 打包 .app
open dist/SvnRepoViewer.app
```
