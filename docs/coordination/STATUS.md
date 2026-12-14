# 进展与决定 · 2026-12-14

**当前阶段**　M0 工程启动。2026-12-14 用户明确要求按 Agent 架构与开发计划开始开发。本轮先实施 A01 的 iPhone 应用入口、按需权限及恢复、测试目标、构建和验证。研究线同步推进 R02 近轴误差与 R01 / R10 盲评设计。核心私有，不授权发布、外传素材或变更许可。

[首轮里程碑](https://github.com/alanzhou001/ViewFinder/milestone/1) · [全部任务](https://github.com/alanzhou001/ViewFinder/issues) · [V3 计划](../ViewFinder-Plan-V3.md) · [执行方式](README.md)

## 本轮看板

| 工作包 | 主责 | 已有证据 | 下一步与条件 |
| --- | --- | --- | --- |
| [#1 A01 工程启动](https://github.com/alanzhou001/ViewFinder/issues/1) | 工程副 Agent | [0aca67b](https://github.com/alanzhou001/ViewFinder/commit/0aca67bd9330dd3e9b0d6232d1ed9fb92e42a2a9) 入口与按需权限。未签名 Debug、Release 通过，模拟器 10/10 | [签名、普通 iPhone 与 Log 候选 Pro 真机表](../engineering/A01-device-check.md)。仍需拒绝、恢复、运动样本及 T12 证据 |
| [#2 商用准备](https://github.com/alanzhou001/ViewFinder/issues/2) | 主 Agent | [核心私有决定与台账](../rights/README.md) | 首次引入、升级、分发或拆出模块时复核用途、权属及再分发条款 |
| [#3 R01 / R10 构图偏好](https://github.com/alanzhou001/ViewFinder/issues/3) | 研究副 Agent | [R10 盲评设计](../research/R10-blind-review.md) 已复核，明确失败与缺失的分母 | 取得素材授权，锁定分组、时限和否决条件后试点。权重和效果均未实测 |
| [#4 H001 单轴转角](https://github.com/alanzhou001/ViewFinder/issues/4) | 主 Agent | [近轴反例](../research/R02-near-axis.md) 已独立复算。保留 [v0.1.0](../handoffs/H001.md) 精确共轴条件 | 待 A04 实机标定与 B04 前置完成，暂不显示角度 |
| [#5 A02–A08 设备能力](https://github.com/alanzhou001/ViewFinder/issues/5) | 工程副 Agent | [公开接口与验证矩阵](../engineering/ios-capabilities.md) | 可继续准备测试表。待 A01 后真机验证，未证明任何 AR 与专业录制组合 |
| [#6 R05 / B04 / C04 HUD](https://github.com/alanzhou001/ViewFinder/issues/6) | 工程交互、研究复核 | [两张参考及状态表](../engineering/hud.md) | 先做无文字看图走查。镜像、过期、双轴与停步均要单测 |

V3 的 41 项任务保留原始基线。A01 部分完成，M0 仍未通过。单元测试和模拟器冷启动仅覆盖 T12 的部分权限行为。当前应用不启动采集、入库、空间跟踪或模型请求。

## 决定记录

| 编号 | 决定 | 谁可改变及重新评估条件 |
| --- | --- | --- |
| D-001 | 主 Agent 统筹研究与工程两条线，每线由副 Agent 领导可复用的成员，独立评审报告给主 Agent | 主 Agent 按并发能力分批调度，不能合并作者和独立评审的证据 |
| D-002 | 核心仓库私有，权利保留。未来通用模块单独开源评估 | 项目所有者明确范围与许可后再处理 |
| D-003 | 准备阶段仅授权框架、文档与仓库。原有产品文件以 [6cf0d1b](https://github.com/alanzhou001/ViewFinder/commit/6cf0d1bfe2aac76fc9c84917f0b8987feab37bb8) 为基线 | 后续工程授权见 D-006 |
| D-004 | H001 v0.1.0 采纳为合成对照，禁止推断平移米数及双轴指令 | 近轴误差已复核。仍需实机坐标映射和转向证据，再由主 Agent 评审 |
| D-005 | R01 惩罚函数暂作对照，不进入默认推荐 | 取得经授权的成片盲测、耗时及失败率数据后复核 |
| D-006 | 用户于 2026-12-14 明确启动 V3 工程实现。自 `0aff616` 起允许按依赖修改 Swift、Xcode、必要配置和测试，第一项为 #1 A01 | 按任务复核。两类设备启动与权限恢复有记录后才开放 A02、A05 验收。H001 仍限合成对照，未获实机证据不得启用 |

## 本轮实际完成的协作

研究负责人复算 R02，研究成员提交 R10，独立评审复核后通过[研究 PR #7](https://github.com/alanzhou001/ViewFinder/pull/7)。工程负责人实现权限服务与测试，工程成员整理真机表，主 Agent 完成入口、界面、工程配置和联调。独立评审指出后台切换时的旧请求问题，已改为点按时同步登记并在退后台时取消，增加回归用例。

本机未检出有效代码签名身份，已配对的两台 Pro 均未连接可用。下一步在具备签名的环境执行 A01 真机表，记录普通机和 Log 候选 Pro 各自的启动与恢复情况。
