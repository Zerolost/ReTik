<p align="center"><img src="https://raw.githubusercontent.com/Zerolost/ReTik/main/docs/brand/app-icon.png" width="128" alt="ReTik icon"></p>

<h1 align="center">ReTik</h1>

<p align="center">原生 SwiftUI 的第三方抖音客户端。</p>

ReTik 是一个独立维护的开源项目，提供推荐、关注、直播、评论、私信、消息中心和个人内容管理功能。应用不提供官方账号服务，也不运营内容服务器，账号请求由用户设备直接发往抖音网页接口。

## 目录

- [特性](#特性)
- [获取与安装](#获取与安装)
- [签名 App 导入与更新](#签名-app-导入与更新)
- [构建](#构建)
- [校验](#校验)
- [已知限制](#已知限制)
- [致谢](#致谢)
- [许可证](#许可证)

## 特性

- 推荐、关注、直播和上下滑播放
- 评论、回复、弹幕、消息中心和私信
- iOS 26 Liquid Glass 界面
- Duo 折叠屏与 iPad 布局
- 本地视频缓存、离线播放和播放进度恢复
- 多种播放工具栏和主题模式
- 在 App 内打开 [LCSign](loadcontroller://import?url=https%3A%2F%2Fgithub.com%2FZerolost%2FReTik%2Freleases%2Fdownload%2Fv1.7.6%2FReTik.ipa&name=ReTik.ipa) 完成签名与更新
- 新版更新菜单也支持易能签导入，或直接下载 IPA 手动签名

## 获取与安装

从 [GitHub Releases](https://github.com/Zerolost/ReTik/releases) 查看版本说明和可用安装包。安装包是否已签名以对应版本说明为准；未签名 IPA 需要先导入签名工具，使用自己的证书签名后再安装。也可以按下方构建步骤从源码生成 iOS App，并使用 Xcode 选择开发团队进行签名安装。可使用 [LCSign](https://www.sign.lc/install) 导入 IPA、配置签名并安装到设备。

## 签名 App 导入与更新

ReTik 的“关于”页和新版本提示提供相同的更新菜单：选择 LCSign、易能签，或直接下载 IPA。远程导入链接交由 iOS 打开；如果 `UIApplication.open` 的完成回调报告 URL 未能打开，ReTik 会尝试打开 IPA 下载地址。该回调只反映系统是否处理了打开请求，不代表目标签名 App 已成功下载或导入；如果目标 App 已打开但未完成导入，请从菜单选择“下载 IPA”，再在 iOS“文件”中使用系统分享导入。当前实现不调用 `canOpenURL`，因此不需要为这两个 scheme 添加 `LSApplicationQueriesSchemes` 查询白名单。

| App | ReTik 使用的链接 | 核实情况 |
| --- | --- | --- |
| LCSign | 现有 `loadcontroller://import` 导入链接 | 本项目既有支持，予以保留；见 [ReTik 1.7.6 更新说明](https://github.com/Zerolost/ReTik/blob/main/docs/releases/v1.7.6.md)。[LCSign 官方站点](https://www.sign.lc)说明其签名与 IPA 工作流，但未公开 URL Scheme 参数文档；本次不将站点描述作为新增 scheme 语法的证据。 |
| 易能签 EnSign | `enq-app://install/` 加完整 HTTPS IPA 地址 | 已由 [易能签官方 URL Scheme 指南](https://github.com/cc158999/EnSign/blob/main/docs/url-scheme.md)核实：此入口创建 `.ipa` / `.tipa` 下载任务，文档要求保留完整 HTTPS 地址。 |
| 全能签 | 未接入 | [全能签官网](https://sign.drnrt8.cn/)介绍其 iOS 签名服务，但未找到可核实的官方文档或官方项目，证明某个 scheme 能直接下载并导入远程 IPA。仅有 scheme 注册或社区猜测不足以证明导入能力，因此不拼接链接。 |
| 轻松签（ESign） | 未接入 | [轻松签官网](https://sign.heilifun.com/)介绍其 iOS 签名服务，但未找到可核实的一手公开文档，证明其支持通过外部 scheme 下载并导入远程 IPA；不根据应用名、唤起 scheme 或非官方教程推测。 |

如果签名工具未安装，请使用菜单中的“下载 IPA”；之后可在 Safari 下载列表或“文件”中继续手动导入。第三方 App 是否安装、是否注册相应 scheme，以及其后续签名和安装是否成功，均由 iOS 和该 App 决定。

## 构建

最低运行版本为 iOS 26.0；构建需要 Xcode 27（提供本项目使用的 iOS 27.1 API 的 SDK），与[归档工作流](.github/workflows/ipa.yml)的 `xcode-27` runner 一致。在 macOS 上从仓库根目录执行以下命令，可复现 CI 的设备归档和未签名 IPA 打包流程：

```sh
set -euo pipefail
./scripts/fetch-vlckit.sh
BUILD_DIR="$(mktemp -d)"
xcodebuild archive \
  -project ReTik.xcodeproj \
  -scheme ReTik \
  -configuration Release \
  -sdk iphoneos \
  -archivePath "$BUILD_DIR/ReTik.xcarchive" \
  -derivedDataPath "$BUILD_DIR/DerivedData" \
  -clonedSourcePackagesDirPath "$BUILD_DIR/SourcePackages" \
  -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY=''
python3 scripts/package_unsigned.py \
  "$BUILD_DIR/ReTik.xcarchive/Products/Applications/ReTik.app" \
  "$BUILD_DIR/unsigned-ipa"
```

第一步会准备必须的 VLCKit 二进制（若尚未下载则获取并校验）；最后一步输出未签名设备 IPA 和校验文件。该产物**不能直接安装到设备**，需先由签名工具使用有效证书签名。若要通过 Xcode 直接在自己的设备上运行，需连接设备、在 Xcode 选择有效开发团队及所需配置文件，并使用允许代码签名的 Xcode Run 流程；是否能签名、安装取决于证书、配置文件和设备授权。模拟器构建也不能作为设备 IPA 安装。仓库已包含可直接打开的 `ReTik.xcodeproj`，只有修改 `project.yml` 后才需使用 XcodeGen 重新生成工程。

## 校验

在有 Swift 工具链的环境中，可执行签名链接回归测试。脚本会用 `swiftc` 单独编译纯 Foundation 的链接构造代码，同时静态检查关于页和更新提示复用同一组操作、IPA fallback，以及 `ReTik.xcodeproj/project.pbxproj` 中新增 Swift 源文件已被 app target 编译、没有悬空 PBX 对象引用：

```sh
python3 scripts/test_update_signer_links.py
swiftc -frontend -parse ReTik/UpdateLinks.swift ReTik/UpdateChecker.swift ReTik/DYSettingsScreen.swift ReTik/DDReleaseNotes.swift
git diff --check
```

完整 iOS app 构建仍需 macOS 上的 Xcode 27 和工作流所需的工具；非 macOS 环境没有 `xcodebuild` 时无法在本机完成归档验证。

## 已知限制

- ReTik 是非官方第三方客户端，与抖音/字节跳动无隶属关系；网页接口属于上游实现，可能随时变化或暂时不可用。
- 网络、账号登录状态和上游策略会影响具体功能；仓库版本说明记录已知变动和修复。
- 远程 IPA scheme 仅在有可验证导入协议时启用；不支持的签名工具可以先下载 IPA，再使用系统分享或工具自身的导入功能。

## 致谢

ReTik 是基于 [DuoDuo](https://github.com/81199000/DouDuo)独立发展的项目。感谢 [DuoDuo](https://github.com/81199000/DouDuo)贡献者对 SwiftUI 播放、折叠屏布局和接口适配的探索。

## 许可证

本项目遵循仓库中的 GPL-3.0 许可证。第三方代码与协议来源见 [NOTICE](NOTICE)。
