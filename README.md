# ViewFinder

iPhone 摄影助手。用目标框和箭头引导构图，用空间门和镜头方向提示引导运镜。曝光、快门、调色和模型建议由摄影者掌控，原片不写入 HUD 或生成内容。

**当前阶段 · M0 启动与权限验证**　用 Xcode 打开 [ViewFinder.xcodeproj](ViewFinder.xcodeproj)，选择 ViewFinder 方案和 iPhone 模拟器运行。首页可分别验证相机、麦克风、照片仅添加与运动活动授权，启动时不会自动请求权限。当前版本尚无预览、拍摄或录音。

通用 iOS 未签名 Debug 和 Release 构建通过，模拟器 10 项测试通过。A01 仍需签名及[两类真机验证](docs/engineering/A01-device-check.md)。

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

上图用于内部交互评审。示意角度、距离和路径不代表实测精度。两种取景界面尚未接入。

## 权利与维护

[权利声明](LICENSE)　·　[提交研究交接](docs/handoffs/TEMPLATE.md)　·　[首轮里程碑](https://github.com/alanzhou001/ViewFinder/milestone/1)

项目保留核心产品权利。通用模块只有在另行审核并单独授权后才可对外发布。勿提交原始人像、录音、位置、签名文件、密钥、未经审查的模型或素材。
