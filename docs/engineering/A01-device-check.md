# A01 · iPhone 启动与权限验收

[任务 #1](https://github.com/alanzhou001/ViewFinder/issues/1) · [V3 第 14、20 页](../ViewFinder-Plan-V3.md) · [机型选择与后续验收](ios-capabilities.md)

**14 Pro 试点已启动。** [0.1.0（2）记录](V3-pilot.md)补充用户完成信任、首次取景预览和构建 2 升级。下文保留 A01 原始基线，试点不计入两类设备通过。部署候选为 iOS 17.0。两类机型都要独立留证。未覆盖的系统版本继续标为待验证。

## 2026-12-14 A01 原始复测记录

从 [0aca67b](https://github.com/alanzhou001/ViewFinder/commit/0aca67bd9330dd3e9b0d6232d1ed9fb92e42a2a9) 导出干净代码快照，使用 Xcode 27.2（27B52）、iOS SDK 27.2、arm64。初始 [0aff616](https://github.com/alanzhou001/ViewFinder/commit/0aff616f199b8ce51d2344c4951fa1a8b32d6481) 没有入口和测试目标。现有 SwiftUI 入口只打开权限检查页。

| 证据 | 实际结果与边界 |
| --- | --- |
| 工程与产物 | 通用 iOS 的 Debug、Release 未签名构建成功。两个应用包均为 iPhone、最低部署版本 17.0、四项非空权限声明，已编译开发图标，未包含测试包或文档素材。未做真机签名或安装 |
| 模拟器 | 隔离的 iPhone 17 Pro、iOS 27.0。[9 项权限模型测试](../../Tests/Permissions/PermissionModelTests.swift)和[1 项宿主权限声明测试](../../Tests/LaunchConfigurationTests.swift)共 10 项通过，0 失败、0 跳过。权限模型使用替身，不自动操作系统授权弹窗 |
| 页面走查 | 在同一临时模拟器对本应用的 `photos-add` 依次执行 reset、revoke、grant、reset，每次冷启动看到「未询问」「已拒绝 / 去设置」「已允许」「未询问」。无启动索权弹窗。未实际读取或写入照片，未验证用户手点弹窗或设置往返 |
| 已修问题 | 首次走查发现「验证」按钮被截断，修复后复看。独立评审发现点按后快速进后台再返回，旧请求可能延迟发出。改为同步登记，后台取消，回前台只刷新。回归用例另查旧回调不会清除同项新请求 |
| 环境限制 | 模拟器相机格式查询有 FigCaptureSourceSimulator 日志，相机和运动显示设备不可用。构建提示无 AppIntents 依赖，跳过元数据提取。未检出有效签名身份。已配对的 iPhone 14 Pro（27.3）与 iPhone 17 Pro（27.0）均未连接可用，也不覆盖普通机。未测试最低系统、运动样本、采集、网络流量或导出 |

在仓库根目录使用以下命令复测。本机无对应模拟器时用 `xcrun simctl list devices available` 确认可用机型和版本，并在记录里注明替换。

```sh
for configuration in Debug Release; do
  xcodebuild -project ViewFinder.xcodeproj -scheme ViewFinder \
    -configuration "$configuration" -destination 'generic/platform=iOS' \
    CODE_SIGNING_ALLOWED=NO build || break
done
xcodebuild -project ViewFinder.xcodeproj -scheme ViewFinder \
  -configuration Debug -destination 'platform=iOS Simulator,name=iPhone 17 Pro,OS=27.0' \
  -parallel-testing-enabled NO test
```

## 每台设备各填一栏

先核对签名构建的 `ViewFinder.app/Info.plist` 与[项目声明](../../Config/Info.plist)，再从 Xcode 安装。用经授权的测试设备，保留其他应用的隐私设置。首次请求需确认该项处于未决定状态，已有授权的设备另记为恢复或升级测试。

| 操作与通过条件 | 普通 iPhone | 支持 Log 的 Pro |
| --- | --- | --- |
| 记录机型、iOS 版本、提交、构建号、签名安装结果 | 待验证 | 待验证 |
| 冷启动及断网重启。页面可操作，无自动授权弹窗、采集或网络请求 | 待验证 | 待验证 |
| 相机。仅触发视频权限，拒绝后仍能单独检查其他项 | 待验证 | 待验证 |
| 麦克风。仅触发音频权限，拒绝后不开始录音或默认接受静音 | 待验证 | 待验证 |
| 照片。仅请求添加，拒绝后无读取请求、无写入尝试 | 待验证 | 待验证 |
| 运动与健身。仅点按后短暂开启活动更新。核对拒绝、取消及超时后均停止，未保存活动值 | 待验证 | 待验证 |
| 独立核验运动样本是否可用。仅有活动授权时此行仍待验证，不据此启用姿态或空间提示 | 待验证 | 待验证 |
| 快速连点两项、弹窗期间切后台再返回。一次只处理一项，旧结果不覆盖新状态 | 待验证 | 待验证 |
| 已有允许与拒绝混合状态时覆盖安装下一构建。冷启动与系统设置一致，无权限扩张 | 待验证 | 待验证 |
| 受限或无可用硬件时分别显示受限或不可用，不重复索权。无法复现时单列模拟证据 | 待验证 | 待验证 |

四项权限逐项执行同一流程。点按后先拒绝，在系统设置中允许，回到前台核对状态，再撤权并返回，最后重新允许并冷启动。每步记录系统选择、界面实际状态和其他三项是否不变。系统若终止应用，按冷启动记录。无权限、无设备和请求失败分别记录，超时不得显示已允许。

## 核验范围与复测

- [系统权限服务](../../ViewFinder/Permissions/SystemPermissionService.swift)分别使用 [AVFoundation 视频与音频](https://developer.apple.com/documentation/avfoundation/requesting-authorization-to-capture-and-save-media)和 [PhotoKit 仅添加](https://developer.apple.com/documentation/photos/phaccesslevel/addonly)，对应 `NSCameraUsageDescription`、`NSMicrophoneUsageDescription`、`NSPhotoLibraryAddUsageDescription`。拍照、录音、入库及文件回读另验。
- `NSMotionUsageDescription` 对应 [活动授权状态](https://developer.apple.com/documentation/coremotion/cmmotionactivitymanager/authorizationstatus%28%29)与[实时活动更新](https://developer.apple.com/documentation/coremotion/cmmotionactivitymanager/startactivityupdates%28to%3Awithhandler%3A%29)。可用调试断点核对首次回调、授权结束、取消或等待超时后的停止调用，不打印活动内容。设备姿态、运动样本质量及 AR 尺度仍需独立验证。
- T12 本轮只查权限与默认零外发。联网时另用 Instruments 核对应用进程的网络活动，断网运行单独记。仅保存脱敏结果和证据编号，勿提交原始日志、设备标识、签名材料、路径、声音或画面。
- 失败时保留原记录，写明操作、预期、实际、缺陷编号。修复后按原机型及系统重走失败步骤与撤权恢复流程，追加提交、结果和复测人。未获两类真机启动及权限恢复证据前，A01 保持开放，A02、A05 暂不验收。
