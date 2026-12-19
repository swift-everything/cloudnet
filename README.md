<p align="right"><a href="README_EN.md">English</a> · <strong>简体中文</strong></p>

<p align="center"><img src="docs/icon.png" width="96" alt=""></p>
<h1 align="center">cloudnet</h1>

<p align="center"><strong>轻量的 macOS 原生网易云音乐客户端</strong></p>
<p align="center">用熟悉的 Apple Music 布局听网易云歌单，也可以让 AI 帮你点歌、调整队列、回顾最近听过的音乐。</p>

![cloudnet 主页，侧栏、专辑和推荐歌单下方是居中的悬浮播放栏](docs/screenshots/zh-Hans/home.webp)

## 快速开始

支持 **macOS 15 及以上版本**，兼容 Apple Silicon 和 Intel。[下载 0.1.0 通用版 DMG](https://github.com/swift-everything/cloudnet/releases/download/v0.1.0/cloudnet-0.1.0-macOS-universal-r2.dmg)（约 22 MB，含中英文安装说明）。测试版采用临时签名，未经 Apple 公证。

1. **安装**　先退出运行中的 [Kumone](https://github.com/missuo/kumone) 或 cloudnet。打开 DMG，将 **cloudnet** 拖到「应用程序」，再从那里打开。若 Apple 提示无法验证，请看[首次打开说明](#first-open)。原有登录状态、音乐库、播放记录和 `kumone://` 链接均可继续使用。如果下载的是源码，请先[从源码构建](#从源码构建)。
2. **播放第一首歌**　打开 cloudnet。如果出现「开始之前」，答完两道算术题，点击「开始使用」。点侧栏的「搜索」，输入歌名并播放。需要访问个人歌单时，点「登录账号」，用网易云音乐手机端扫码。
3. **连接 AI（可选）**　保持 cloudnet 运行，按 `⌘ ,` 打开「设置 → AI 与 MCP」。开启「启用本机 MCP」，点「复制 Prompt」，粘贴到同一台 Mac 上支持本地 `stdio` 的可信 AI 客户端。连接后可以问「cloudnet 现在在播什么？」

<a id="first-open"></a>

### 首次打开时提示「未打开 cloudnet」

如果提示 Apple 无法验证 cloudnet，先点「完成」。仅当你信任下载来源，且 DMG 的 SHA-256 与[发布页](https://github.com/swift-everything/cloudnet/releases/tag/v0.1.0)对应文件一致时，才继续。

1. 前往「系统设置 → 隐私与安全性」。
2. 向下滚动到「安全性」，找到 cloudnet，点「仍要打开」，按提示验证身份并确认打开。按钮通常在尝试打开后约一小时内可用。过期后可从「应用程序」再次尝试打开。

如果校验值不符，或系统提示应用已损坏、会损害电脑，请停止安装。[Apple 官方说明](https://support.apple.com/zh-cn/102445)

### 交给 Agent

也可以直接把下面这段发给能操作这台 Mac 的 Agent。它会优先复用现有安装和连接。

```text
请帮我在这台 Mac 上安装 cloudnet，并把它接入当前 AI 客户端。

先检查 cloudnet 和已有的 MCP 连接。已安装就复用，已连接就直接验证。
若未安装，优先使用我提供的 DMG 或源码。否则检查
https://github.com/swift-everything/cloudnet 的正式发布包。
若只有源码，按仓库 README 构建。无法访问时请告诉我缺少什么。

打开 cloudnet。首次设置和扫码登录由我完成。
如需配置 MCP，请提示我从「设置 → AI 与 MCP」复制连接 Prompt。
只使用我提供的 command 和 args，按原样配置用户级 cloudnet stdio 服务。
保留其他配置，不读取或展示密钥。若客户端不支持自动配置，请给出手动步骤。

重新连接后用 tools/list 检查可用工具。若有 get_playback_state，
调用一次并告诉我播放状态、歌名和歌手。没有曲目也算连接成功。
验证时只读取状态，不启动播放，不改音量、队列、歌单或权限。
```

## 听歌

点播放栏里的封面进入**沉浸播放**，背景会随封面变色。右下角可以切换歌词、评论和队列。点任意一句同步歌词跳到对应位置，按 `Esc` 返回。

![沉浸播放，左侧显示封面和控制按钮，右侧高亮当前歌词](docs/screenshots/zh-Hans/now-playing.webp)

- **歌词**　用右下角的设置按钮切换居中或左对齐。主窗口显示歌词时，按 `⌘ +` 放大、`⌘ −` 缩小、`⌘ 0` 还原字号。
- **播放栏**　悬停在进度条上预览时间和歌词。右键点随机或循环按钮，可以直接选择播放模式。
- **离线收听**　在歌曲菜单或歌单页面选择下载，之后从侧栏的「已下载」进入。可用音质与下载权限取决于曲目和账号。
- **迷你播放器**　点沉浸播放左上角的小窗按钮。展开歌词或队列后，拖动窗口下边缘调整高度。
- **听歌统计**　在「设置 → 通用」查看每天、每月或每年的收听时长、播放次数和跳过次数。统计只涵盖这台 Mac 上启用记录期间的播放。

<p align="center">
  <img src="docs/screenshots/zh-Hans/mini.webp" width="42%" alt="迷你播放器，封面上方可切换歌词和队列">
  &nbsp;&nbsp;
  <img src="docs/screenshots/zh-Hans/report.webp" width="38%" alt="听歌统计，按月查看每天的收听时长">
</p>

## 让 AI 控制播放

cloudnet 内置本地 MCP 服务，默认关闭。连接后，可以在 AI 客户端里试试下面几种说法。

> 放 15 首适合傍晚散步的华语流行歌，只放进播放队列，不要建歌单。

> 把接下来的歌按歌手交错排列，保留正在播放的这首。

> 比较这周和上周的听歌时长，列出我最近收听时长最多的三位歌手。

**听歌统计和歌单写入需要单独授权。** 新建私人歌单、添加或移除歌曲会在 cloudnet 内请求确认。AI 客户端可能把获准读取的数据发给模型服务商，请勿公开连接 Prompt。详见 [MCP 配置、权限和示例](docs/mcp.md)。

## 从源码构建

使用 Xcode 26 或更高版本，在项目根目录执行以下命令。若本地缺少 MLX 的 Metal 资源，构建脚本会用 Python 3 下载并校验固定版本。

```bash
SWIFT_BUILD_FLAGS="--build-system native" \
ARCHES="arm64 x86_64" \
FETCH_MLX_METALLIB=1 \
Scripts/build-app.sh release
```

构建产物位于 `.build/app/cloudnet.app`。本地构建默认关闭自动更新。截图来自 cloudnet 的离线演示环境，曲目、歌词和收听记录均为示例。

[更新日志](CHANGELOG.md) · [iCloud 同步](docs/icloud-sync/icloud-sync.md) · [iOS 与 CarPlay](docs/ios-zh.md)

## 致谢与许可

cloudnet 基于 [Kumone](https://github.com/missuo/kumone) 开发，Mac 界面使用 Swift 和 AppKit。上游项目参考了 [YesPlayMusic](https://github.com/qier222/YesPlayMusic)、[kaset](https://github.com/sozercan/kaset)、[LyricsX](https://github.com/ddddxxx/LyricsX) 和开源音源匹配项目。

这是独立开发的非官方客户端，与网易云音乐及 Apple 无隶属关系。代码采用 [LGPL-3.0-only](LICENSE) 许可，附 [GPL-3.0 全文](COPYING)。音乐及相关内容的权利归各自权利人所有。
