# 音乐 · iOS 版（锤子音乐复刻 + 网易云在线）

这是仓库里 `ios/` 子工程的说明。安卓工程（`app/`、`gradle/`、根目录 gradle、`android.yml`）完全独立，iOS 的改动不会影响它。

## 是什么

用 Swift + SwiftUI 重写的 iPhone 版「音乐」，界面与交互向安卓版看齐：白底、近黑正文、次要灰、在线页砖红强调、播放红。在线能力直连网易云 weapi，不经过任何自建服务器。

四个底栏标签：

| 标签 | 内容 |
| --- | --- |
| 在线音乐 | 扫码 / 验证码登录、昵称、每日推荐、我喜欢的音乐、云盘、自建歌单（点进去看曲目，点一首播整列）、搜索入口、手动同步 |
| 歌曲 | 每日推荐 + 我喜欢 + 云盘 + 自建歌单去重合并，按歌名/歌手过滤，可切「默认 / A-Z」 |
| 播放列表 | 每日推荐、我喜欢的音乐、云盘、自建歌单各一行，点进二级曲目列表 |
| 更多 | 账号与退出、导入本地音乐、音质说明、清封面缓存、版本与关于 |

播放页：黑胶唱盘（原版 `playing_lp` + 封面圆形旋转 + 唱针摆动）、进度可拖、上下首、红心、列表循环 / 随机 / 单曲循环、逐行歌词（yrc 优先，退 lrc）、播放队列。底部迷你播放条没在播时不显示。

## 构建

```bash
brew install xcodegen
cd ios
xcodegen generate
open SmartisanMusic.xcodeproj
```

- 工程配置只有 `ios/project.yml` 一个事实来源，不要手改 `.xcodeproj/project.pbxproj`（`.xcodeproj` 不提交）。
- 最低 iOS 16，只支持 iPhone 竖屏，`TARGETED_DEVICE_FAMILY=1`。
- 零第三方依赖：没有 CocoaPods，没有 SPM。

命令行出未签名 IPA（本地或 CI 通用）：

```bash
cd ios
xcodebuild -project SmartisanMusic.xcodeproj -scheme SmartisanMusic \
  -sdk iphoneos -configuration Release -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" build
```

GitHub Actions 已配好：push 到 `main` 且改动 `ios/**` 或本工作流时自动跑，也可手动 `workflow_dispatch`。产物是两枚未签名 IPA：

- `SmartisanMusic-iOS-unsigned.ipa`（普通版，不含 CarPlay 场景声明）
- `SmartisanMusic-iOS-CarPlay-unsigned.ipa`（带 CarPlay 场景声明，包内附 `SmartisanMusic.entitlements`）

两包代码完全一致，差别只在 CarPlay 配置。装到真机需要自己签名（如安稳签），用你的证书重签 IPA。

## 需要注意的两点

**ATS 全放开。** `Info.plist` 里 `NSAllowsArbitraryLoads=true`。网易云返回的封面和音频地址可能是 http，iOS 默认会拦，所以必须放开。代价是所有明文请求都不再被系统强制升级，这是为在线播放做的取舍，账号凭证只存在本机 Keychain。

**CarPlay 图标能不能出现，取决于签名权限。** CarPlay audio 需要 `com.apple.developer.carplay-audio` 这个 entitlement。未签名 IPA 里它不生效，用安稳签重签时如果证书不带这项权限，车机上就不会出现这个 App。代码层面 `CPTabBarTemplate` 四标签（每日推荐 / 我喜欢的 / 歌单 / 云盘）、`CPListTemplate` 行、正在播放的 `CPNowPlayingTemplate` 按钮都已接好，并和手机共用同一个播放引擎；车机上不提供登录和输入。

## 目录

```
ios/
  project.yml                 # 工程唯一事实来源
  SmartisanMusic/
    Info.plist
    SmartisanMusic.entitlements
    App/AppDelegate.swift     # UIKit 生命周期、CarPlay 场景路由、登录保活、RootView
    Online/                   # weapi 加密、HTTP、会话、接口、数据仓库
    Playback/                 # 播放引擎、歌词解析、本地导入
    Views/                    # 四个页面 + 播放页 + 组件
    CarPlay/CarPlaySceneDelegate.swift
    Resources/                # 安卓原版 PNG 资源与 Assets.xcassets
```
