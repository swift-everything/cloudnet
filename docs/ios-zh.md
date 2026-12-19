# Kumone 的 iOS 与 iPadOS 工程

[English](ios.md) · [返回 cloudnet](../README_CN.md)

[iOS 工程](../ios) 沿用上游名称 Kumone。cloudnet 的 DMG 仅包含 Mac 应用。

## 安装与更新

iOS 16 及以上版本可以使用 [Kumone 上游发布页](https://github.com/missuo/kumone/releases) 的 `Kumone-iOS-x.y.z.ipa`。这个文件未签名，可通过 [AltStore](https://altstore.io)、[SideStore](https://sidestore.io)、[Sideloadly](https://sideloadly.io) 或 Xcode 用自己的 Apple ID 签名安装。

前往「设置 → 关于 → 检查更新」，用原来的工具安装新版 IPA，以保留登录状态和设置。AltStore 与 SideStore 可添加 [Kumone 软件源](https://github.com/missuo/kumone/releases/latest/download/altstore.json) 跟踪更新。已安装 [TrollStore](https://github.com/opa334/TrollStore) 的设备可以从应用内把下载好的 IPA 交给 TrollStore 安装。

## CarPlay

[CarPlay 功能](../Sources/Kumone/Core/CarPlay) 默认关闭，构建时会省略对应的场景声明和签名权限。要在真机启用，请先向 Apple [申请 CarPlay 音频权限](https://developer.apple.com/contact/carplay/)，为 [App ID](https://developer.apple.com/account/resources/identifiers/list) 启用 CarPlay Audio，再重新生成描述文件。

在项目根目录运行 `make configure-carplay`，按 `⌘ ⇧ K` 清理构建目录后重新编译。脚本在 `ios/Config/Generated/` 生成配置副本，并通过 `ios/Config/CarPlay.local.xcconfig` 引用。运行 `make configure` 可恢复默认构建。

在 Xcode 中打开模拟器，选择「I/O → External Displays → CarPlay」即可测试车载显示。

## TestFlight

[TestFlight 配置](../ios/Config/TestFlight.xcconfig) 将 `KumoneDistribution` 设为 `testflight`，隐藏应用内更新入口。Debug 和 Release 保留侧载更新流程。

```bash
export KUMONE_TEAM_ID=XXXXXXXXXX
make testflight                          # 在本地归档并导出
make testflight UPLOAD=1                 # 上传到 App Store Connect
make testflight UPLOAD=1 CARPLAY=1       # 获批后上传支持 CarPlay 的构建
```

本地归档导出到 `.build/testflight/export/KumoneIOS.ipa`。团队 ID 也可以在 `ios/Config/TestFlight.local.xcconfig` 里通过 `DEVELOPMENT_TEAM` 指定。[导出脚本](../Scripts/testflight.sh) 默认从最新的 `v*` 标签读取版本号，用提交数作为构建号，也可以用 `--version` 和 `--build` 指定。

自动上传时可设置 `ASC_KEY_ID`、`ASC_ISSUER_ID` 和 `ASC_KEY_PATH`，否则脚本使用 Xcode 已登录的账号。请勿将本地签名配置和密钥提交到 Git。
