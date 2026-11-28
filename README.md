<p align="center"><img src="docs/brand/app-icon.png" width="128" alt="ReTik icon"></p>

<h1 align="center">ReTik</h1>

<p align="center">原生 SwiftUI 的第三方抖音客户端，面向 iPhone、iPad 和 Duo 折叠屏设备。</p>

ReTik 是一个独立维护的开源项目，提供推荐、关注、直播、评论、私信、消息中心和个人内容管理功能。应用不提供官方账号服务，也不运营内容服务器，账号请求由用户设备直接发往抖音网页接口。

## 特性

- 推荐、关注、直播和上下滑播放
- 评论、回复、弹幕、消息中心和私信
- iOS 26 Liquid Glass 界面
- Duo 折叠屏与 iPad 布局
- 本地视频缓存、离线播放和播放进度恢复
- 多种播放工具栏和主题模式
- 在 App 内打开 LCSign 完成签名与更新

## 构建

项目支持 iOS / iPadOS 26.0 及以上。GitHub Actions 使用 Xcode 27 构建设备版未签名 IPA，并上传 IPA 与 SHA-256 校验文件。

```sh
xcodebuild archive \
  -project ReTik.xcodeproj \
  -scheme ReTik \
  -configuration Release \
  -sdk iphoneos
```

构建完成后，可使用 [LCSign](https://www.sign.lc/install) 导入 IPA、配置签名并安装到设备。

## 致谢

ReTik 的基础工程和部分设计思路来自 [DuoDuo](https://github.com/Zerolost/DouDuo-For-iPhone)。感谢 DuoDuo 贡献者对 SwiftUI 播放、折叠屏布局和抖音接口适配的探索。ReTik 在独立仓库中继续维护，并保留上游许可证与第三方代码声明。

## 许可证

本项目遵循仓库中的 GPL-3.0 许可证。第三方代码与协议来源见 [NOTICE](NOTICE)。
