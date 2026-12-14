# 进展与决定 · 2026-12-14

**当前阶段**　研究与工程准备并行。只进行 Agent 框架、文档、仓库维护和只读核对。保留原有源码。尚未授权应用实现或对外发布。核心私有，未来可单独评估通用模块。

[首轮里程碑](https://github.com/alanzhou001/ViewFinder/milestone/1) · [全部任务](https://github.com/alanzhou001/ViewFinder/issues) · [V3 计划](../ViewFinder-Plan-V3.md) · [执行方式](README.md)

## 本轮看板

| 工作包 | 主责 | 已有证据 | 下一步与条件 |
| --- | --- | --- | --- |
| [#1 A01 工程启动](https://github.com/alanzhou001/ViewFinder/issues/1) | 工程副 Agent | [原有 7 文件与构建缺口](../engineering/README.md)。通用 iOS 构建在链接时报缺少 _main | 等用户明确开始编码。再单独补入口与测试目标，签名和两类真机验证另做 |
| [#2 商用准备](https://github.com/alanzhou001/ViewFinder/issues/2) | 主 Agent | [核心私有决定与台账](../rights/README.md) | 首次引入、升级、分发或拆出模块时复核用途、权属及再分发条款 |
| [#3 R01 / R10 构图偏好](https://github.com/alanzhou001/ViewFinder/issues/3) | 研究副 Agent | [四篇论文、四组手算和反例](../research/R01-preference.md) 已复核 | 细化盲选、失败分母与素材授权。权重和效果均未实测 |
| [#4 H001 单轴转角](https://github.com/alanzhou001/ViewFinder/issues/4) | 主 Agent | [v0.1.0 交接单](../handoffs/H001.md)。合成值与退出规范通过纸面复核 | R02 评估近轴误差。A04 与 B04 按各自依赖推进，暂不接入 |
| [#5 A02–A08 设备能力](https://github.com/alanzhou001/ViewFinder/issues/5) | 工程副 Agent | [公开接口与验证矩阵](../engineering/ios-capabilities.md) | 可继续准备测试表。待 A01 后真机验证，未证明任何 AR 与专业录制组合 |
| [#6 R05 / B04 / C04 HUD](https://github.com/alanzhou001/ViewFinder/issues/6) | 工程交互、研究复核 | [两张参考及状态表](../engineering/hud.md) | 先做无文字看图走查。镜像、过期、双轴与停步均要单测 |

本表列出当前六个工作包。V3 的 41 个工程任务未因文档交付自动完成，M0 仍未通过。T01–T12 是验收设计，尚无应用级测试通过记录。

## 决定记录

| 编号 | 决定 | 谁可改变及重新评估条件 |
| --- | --- | --- |
| D-001 | 主 Agent 统筹研究与工程两条线，每线由副 Agent 领导可复用的成员，独立评审报告给主 Agent | 主 Agent 按并发能力分批调度，不能合并作者和独立评审的证据 |
| D-002 | 核心仓库私有，权利保留。未来通用模块单独开源评估 | 项目所有者明确范围与许可后再处理 |
| D-003 | 用户本轮仅授权框架、文档与仓库。原有产品文件以 [6cf0d1b](https://github.com/alanzhou001/ViewFinder/commit/6cf0d1bfe2aac76fc9c84917f0b8987feab37bb8) 为基线 | 用户后续明确启动产品开发时记录授权任务 |
| D-004 | H001 v0.1.0 采纳为合成对照，禁止推断平移米数及双轴指令 | 补齐近轴误差与坐标映射后，主 Agent 另行评审 |
| D-005 | R01 惩罚函数暂作对照，不进入默认推荐 | 取得经授权的成片盲测、耗时及失败率数据后复核 |

## 本轮实际完成的协作

研究负责人分配几何推导，自己完成构图偏好与研究队列。工程负责人分配设备接口和 HUD，汇总现有模块及依赖。两组分别核对 G01–G08 数值。独立评审复算 R01、复核 G09–G12 预期并提出偏心主点、镜像指令与硬约束问题。主 Agent 将修正写入设计和交接，保留实机与产品阻塞。
