# ViewFinder

iPhone 摄影助手。用目标框和箭头引导构图，用空间门和镜头方向提示引导运镜。曝光、快门、调色和模型建议由摄影者掌控，原片不写入 HUD 或生成内容。

**当前开发版 · 0.4.0（7）**　[自然场景拍照引导](docs/engineering/B06-photo-assistant.md)加入边缘跟踪与重认、同次照片误差报告、具备证据时的单轴转向与稳定反馈、可选 DeepSeek 比较和独立三维预览。201 项模拟器测试通过，已在 iPhone 18 Pro 上原位升级并启动。包含[横屏半透明参数栏](docs/engineering/B05-landscape-preview.md)。实机精度与现场识别率待核对。

**上一真机版 · 0.3.0（5）**　[照片点选与二维构图](docs/engineering/B04-subject.md)支持选择主体细节、补选和排除、手动画框、拖动落点。相机可用时读取同帧内参。170 项模拟器测试通过，已在 iPhone 18 Pro 上原位更新并启动，实拍效果待核验。

**风景与建筑拍照试验**　用 Xcode 打开 [ViewFinder.xcodeproj](ViewFinder.xcodeproj)，选择 ViewFinder 方案。开发构建在后摄「照片 → 引导 → 风景建筑」中试用水平边界、建筑透视与道路引导线。支持按设备能力点选倍率、连续捏合缩放、实体拍照键和相机控制滑动变焦。主测机为 iPhone 18 Pro，视频运镜暂停，云端比较需逐次确认。[0.2.1（4）使用说明与验证范围](docs/engineering/B03-landscape.md)

[0.1.0（2）试用说明和证据](docs/engineering/V3-pilot.md)　已在 iPhone 14 Pro 完成开发签名、安装、启动和覆盖更新，首个取景构建由使用者确认预览正常。模拟器 87 项测试通过。[两类真机](docs/engineering/A01-device-check.md)及原件、声音、路线和持续录制仍待验收。

[查看本轮工作看板](docs/coordination/STATUS.md)　·　[GitHub Issues](https://github.com/alanzhou001/ViewFinder/issues)　·　[开发计划 V3](docs/ViewFinder-Plan-V3.md)　·　[41 项工程基线](docs/ViewFinder-Tasks-V3.csv)

## 两支团队如何合作

主 Agent 统一分配任务、协调研究和工程、决定何时接受某一版结论。研究与工程同步推进，分别由副 Agent 分工和复核。交接需要适用范围、可复现证据、反例和退出条件。

| 入口 | 可以查到什么 |
| --- | --- |
| [Agent 运行规则](AGENTS.md) · [协作与决策](docs/coordination/README.md) | 主 Agent、两个副 Agent、可复用成员、独立评审和跨轮续作 |
| [研究队列](docs/research/README.md) | 10 个课题与工程依赖、[构图偏好](docs/research/R01-preference.md)和[单轴机位几何](docs/research/R02-geometry.md) |
| [工程基线](docs/engineering/README.md) | 已有代码与缺口、模块边界、[iPhone 接口和验证矩阵](docs/engineering/ios-capabilities.md)、[HUD 状态与验收](docs/engineering/hud.md) |
| [首份交接单 H001](docs/handoffs/H001.md) | 从 R02 到 A04、B04 和 T02。只接受合成算例和失效规范，工程接入暂停 |
| [应用内的 AI 调用策略](docs/ViewFinder-AI-Strategy.md) | 低频规划和端侧实时控制。最新范围以 V3 与决定记录为准 |
| [商用与第三方材料](docs/rights/README.md) | 资产台账、引入和分发检查、未来通用模块的拆分条件 |

## 取景器概念

| 照片构图 | 运镜与镜头朝向 |
| --- | --- |
| <img src="docs/design/framing.png" width="185" alt="偏心人像构图与转角提示" /> | <img src="docs/design/motion.png" width="510" alt="空间门引导走位，箭头指示镜头转向" /> |

上图用于内部交互评审。示意角度、距离和路径不代表实测精度。当前仅启用二维取景辅助，三门路线使用独立合成回放。

## 权利与维护

[权利声明](LICENSE)　·　[提交研究交接](docs/handoffs/TEMPLATE.md)　·　[首轮里程碑](https://github.com/alanzhou001/ViewFinder/milestone/1)

项目保留核心产品权利。通用模块只有在另行审核并单独授权后才可对外发布。勿提交原始人像、录音、位置、签名文件、密钥、未经审查的模型或素材。
