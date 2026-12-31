<p align="center">
  <img src="Resources/AppIcon.png" width="112" height="112" alt="Pluck Icon" />
</p>

<h1 align="center">Pluck</h1>

<p align="center">
  轻量原生 macOS 剪贴板历史 + 丝滑截图贴图 + 离线 OCR / 翻译 + MCP 工具
</p>

<p align="center">
  <img src="docs/screenshots/clipboard-panel.png" width="820" alt="Pluck Clipboard Panel" />
</p>

---

## 核心特性

- **低内存原生常驻**：纯 Swift / AppKit / SwiftUI + SQLite WAL / FTS5 构建；图片优先按原始数据哈希去重后落盘缩略图，回写剪贴板免整图解码，常驻内存约 **45 MB**。
- **悬浮剪贴板卡片**（默认 `⌘2`）：
  - Liquid Glass 悬浮卡片网格，支持拖拽移动与多显示器位置记忆（屏幕中央 / 跟随鼠标 / 记住上次位置）。
  - 即时全文搜索、分类筛选（全部 / 置顶 / 图片 / 文本 / 网址 / 代码）、精准时间显示、`⌥1`–`⌥9` 及方向键快捷操作。
  - 可选开启 **选中后自动粘贴到当前焦点**（需辅助功能权限）。
  - 隐私保护：过滤密码管理器敏感内容，支持应用黑名单与保留策略（天数 / 最大条数，置顶条目受保护）。
- **Snipaste 风格截图 & 桌面贴图**（默认 `⌘1`）：
  - `ScreenCaptureKit` 多屏并行截屏 + 硬件加速图层合成，二次截图保留桌面已有贴图；支持窗口自动吸附与像素放大镜（按 `C` 复制 HEX 色值）。
  - 标注工具条支持矩形、椭圆、箭头、画笔、序号、荧光笔、马赛克、文字（支持拖动、双击编辑与 `⌘Z` / `⌘⇧Z` 撤销重做）。
  - **桌面贴图增强**（`T`）：支持鼠标滚轮与触控板双指捏合平滑缩放、**在贴图上直接按 `T` 输入/拖动/编辑文字**、右键识别文字（OCR）/ 翻译、透明度切换与鼠标穿透模式。
- **离线 OCR & 翻译**：截图或贴图右键即可调用系统原生 `Vision` 与 `Translation` 框架进行离线文字识别与翻译（`⌘↩` 复制结果）。
- **统计看板**：按天与 24 小时时段统计复制次数及高频来源应用。
- **内置零常驻内存 MCP Server (`pluck-mcp`)**：通过 `stdio` 共享本地 SQLite 数据库，供 AI 客户端安全读取历史或写入剪贴板（可在设置页控制开关与权限并一键复制配置）。

<p align="center">
  <img src="docs/screenshots/screenshot-toolbar.png" width="820" alt="Pluck Screenshot Toolbar" />
</p>

<p align="center">
  <img src="docs/screenshots/menubar-ocr.png" width="820" alt="Pluck Status Popover & OCR" />
</p>

---

## 系统要求

- **macOS 26.0 (Tahoe)** 及以上（Apple Silicon / Xcode 26 工具链）

---

## 安装与使用

### 方式一：Homebrew Tap 安装（推荐）
```bash
brew tap manzijian/pluck
brew install --cask --no-quarantine pluck
```

升级版本：
```bash
brew upgrade --cask --no-quarantine pluck
```

### 方式二：下载 Release 打包版
1. 前往 [Releases](https://github.com/manzijian/Pluck/releases) 下载 `Pluck-vX.Y.Z-macOS.dmg` 或 `Pluck-vX.Y.Z-macOS.zip`。
2. 将 `Pluck.app` 拖入 `/Applications` 文件夹。
3. 由于开源发布版本当前采用本地签名（Ad-hoc），如首次打开遇到系统安全提示，可执行一次或在「系统设置 → 隐私与安全性」点击「仍要打开」：
   ```bash
   xattr -cr /Applications/Pluck.app
   ```
4. 首次使用截图时，在「系统设置 → 隐私与安全性 → 屏幕录制」中勾选 **Pluck**；若开启自动粘贴，还需在「辅助功能」中勾选 **Pluck**。

### 方式三：从源码编译
```bash
git clone https://github.com/manzijian/Pluck.git
cd Pluck
./scripts/build_app.sh
open build/Pluck.app
```

运行单元测试：
```bash
swift test
```

---

## 更新方式

- 应用内：启动及每 24 小时自动检测新版本（状态栏菜单内提示），也可在 **设置 → 通用 → 版本「检查更新」** 手动检查。
- 开发者发版：运行 `./scripts/release.sh v1.0.3` 即可自动测试、打包 `.zip`/`.dmg` 并推送 GitHub Release（或将 [docs/github-actions-release.yml](docs/github-actions-release.yml) 放入 `.github/workflows/release.yml` 启用云端自动构建）。

---

## MCP 安全与接入配置

Pluck 内置轻量 `stdio` MCP 工具 (`pluck-mcp`)，平时 **0 常驻内存**，仅在 AI 客户端调用时按需拉起；在权限设计上采用三层默认隔离：

1. **默认关闭，手动开启**：MCP 服务默认处于关闭状态（写入剪贴板同样默认关闭），需在 **设置 → MCP** 手动开启后才可被外部客户端调用。
2. **读取范围可控**：支持限制 AI 可访问的剪贴板范围——**仅最近 10 条**（默认）、**全部历史** 或 **仅允许搜索**（禁止直接拉取最近列表）。
3. **敏感内容正则脱敏（默认开启）**：返回前自动校验密码赋值、私钥块、API Token / JWT 与符合 Luhn 校验的银行卡号，命中条目**直接过滤不返回**。

在 **设置 → MCP** 启用后，可直接复制本地配置到 Claude Code / Cursor / Antigravity 等客户端：

```json
{
  "mcpServers": {
    "pluck": {
      "command": "/Applications/Pluck.app/Contents/MacOS/pluck-mcp",
      "args": []
    }
  }
}
```

提供工具：`get_recent_clipboard`、`search_clipboard`、`get_clipboard_stats`、`copy_to_clipboard`。

---

## License

[MIT](LICENSE)
