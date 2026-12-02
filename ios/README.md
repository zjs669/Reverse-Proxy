# Reverse-Proxy iOS 版

把 Go 网关编进 iOS App 进程内运行，界面用 WKWebView 直接复用已有的 Web 管理台。

## 为什么不能像 Android 那样跑二进制

Android 版把网关编成 `libreverse-proxy.so`，通过 JNI 在 App 进程里加载 —— 本质仍是**进程内**运行。iOS 对这一点更严：

- 不允许 `fork/exec` 外部可执行文件，"带一个 Go 二进制再拉起来"完全走不通；
- 动态库只能来自签名过的 .app 包内，不能运行时下载或生成；
- JIT / 可执行内存（W^X）在 hardened runtime 下被禁，`wazero` 的编译模式用不了。

因此 iOS 的做法是：用 **gomobile bind** 把网关编成 `Gateway.xcframework`，作为静态库链进 App，网关与 UI 同进程，监听 `127.0.0.1`。

## 目录结构

```
ios/
├── project.yml         XcodeGen 工程定义（生成 .xcodeproj）
├── ReverseProxy/
│   ├── App.swift       全部界面代码（桥接 + 主界面 + 入口）
│   └── Assets.xcassets 图标
├── Frameworks/         gomobile 产物，含 Gateway.xcframework（生成物）
├── scripts/build.sh    macOS 一键构建
└── README.md
```

## 前置条件（缺一不可）

| 依赖 | 版本 | 说明 |
|---|---|---|
| macOS | 13+ | iOS 编译只能在 macOS 上做 |
| Xcode | 15+ | 提供 iOS SDK 与 clang |
| Go | 1.26+ | gomobile 最新版要求；旧版会报 Go 版本不足 |
| XcodeGen | 最新 | `brew install xcodegen` |

## 构建

```bash
cd ReverseProxy/ios
chmod +x scripts/build.sh
./scripts/build.sh
```

脚本按顺序做的事：

1. 检查 xcodebuild / go / xcodegen
2. `go install gomobile` + `gomobile init`（首次 1-2 分钟）
3. `gomobile bind -target ios/arm64 -o Frameworks/Gateway.xcframework ./mobile`
4. `xcodegen generate` 生成 `ReverseProxy.xcodeproj`
5. `xcodebuild -sdk iphoneos CODE_SIGNING_ALLOWED=NO`
6. 用 `ditto` 打成 `build/ipa/ReverseProxy-unsigned.ipa`

产物：`ios/build/ipa/ReverseProxy-unsigned.ipa`

要在本机模拟器里试，加参数：

```bash
./scripts/build.sh --simulator
```

模拟器切片是 x86_64 + arm64 双架构，体积大一圈；分发用默认的真机切片即可。

## 安装（侧载）

iOS 不允许装未签名应用，脚本产出的 IPA 必须自己签名。

**方式一：Sideloadly（Windows / macOS 都能用）**

1. 下载 Sideloadly，连上 iPhone
2. 把 `ReverseProxy-unsigned.ipa` 拖进去
3. 填自己的 Apple ID（免费账号即可），点 Start
4. 手机「设置 → 通用 → VPN与设备管理」里信任证书

免费 Apple ID 签的应用 **7 天过期**，到期重签一次；付费开发者账号是 1 年。

**方式二：AltStore** —— 在手机上自签，每 7 天自动续签。

**方式三：Xcode 直接跑** —— 打开 `ReverseProxy.xcodeproj`，选自己的 Team，Run 到真机。

## 首次运行

1. 点右上角「启动」，状态点变绿
2. 下方出现管理台（就是 Windows 版那个界面）
3. 在「账号」页添加账号
4. 在「主页」复制 Base URL 与总密钥，填进客户端

数据全部落在 App 沙盒的 Documents 目录：`config.json`、`auths/auth.json`、`data/state.json`、`data/app.log`。删 App 即全部清除。

## 已知限制

**后台会被挂起。** iOS 在 App 进入后台几十秒后会挂起进程，网关随之停止监听，客户端请求失败。这是系统行为，不是 bug。

工程里已声明 `UIBackgroundModes: audio`，原理上可以播放静音音频维持后台，但：

- 这种方式在 App Store 审核里属于滥用后台模式，**上架会被拒**；
- 自用侧载没问题；
- 耗电明显增加。

本项目**没有**在代码里启用静音音频保活，只保留了 Info.plist 声明。需要的话在 `GatewayModel` 里加一个 `AVAudioPlayer` 循环播放空音频即可。

**DeepSeek 供应商可能不可用。** 它的 PoW 求解依赖 `sha3_wasm_bg.wasm`，iOS 上强制走 wazero 解释器模式（见 `internal/upstream/wazero_runtime_ios.go`），理论上可用但慢一个数量级。若实测求解超时，该供应商在 iOS 上不可用，其余三家（CodeBuddy / Trae / Qoder）不受影响。

**未在真机验证。** 本工程在 Windows 上编写，只完成源码与脚本；编译、签名、实机运行都需要在 macOS 上做。首次构建若报错，把 `xcodebuild` 的完整输出发出来。

## 与 Windows 版共用同一份网关代码

`mobile/gateway.go` 只调用 `internal/app` 的 `Run`，与 `cmd/desktop` 完全同一套装配逻辑。差别只有三个 `Options` 字段：

| 字段 | Windows | iOS |
|---|---|---|
| `BaseDir` | exe 所在目录 | 沙盒 Documents |
| `AutoInit` | true | true |
| `OpenAdmin` | true（开浏览器） | false（UI 自己加载） |

所以修 bug 只需改一处，两端同时生效。
