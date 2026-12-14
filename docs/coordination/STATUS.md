# 进展与决定 · 2026-12-14

**当前阶段**　[0.1.0（2）试用版](../engineering/V3-pilot.md) 已在 iPhone 14 Pro 上签名、安装和启动。首份取景构建的预览由用户确认为正常。M0 实机验收未结束。核心私有，不授权发布、外传素材或变更许可。

[首轮里程碑](https://github.com/alanzhou001/ViewFinder/milestone/1) · [全部任务](https://github.com/alanzhou001/ViewFinder/issues) · [V3 计划](../ViewFinder-Plan-V3.md) · [执行方式](README.md)

## 本轮看板

| 工作包 | 主责 | 已有证据 | 下一步与条件 |
| --- | --- | --- | --- |
| [#1 A01 工程启动](https://github.com/alanzhou001/ViewFinder/issues/1) | 工程副 Agent | 完成免费开发签名、14 Pro 信任后启动及升级。保留 A01 原始 10 项测试 | [签名、普通 iPhone 与 Log 候选 Pro 真机表](../engineering/A01-device-check.md)。仍需拒绝、恢复、运动样本及 T12 证据 |
| [#2 商用准备](https://github.com/alanzhou001/ViewFinder/issues/2) | 主 Agent | [核心私有决定与台账](../rights/README.md) | 首次引入、升级、分发或拆出模块时复核用途、权属及再分发条款 |
| [#3 R01 / R10 构图偏好](https://github.com/alanzhou001/ViewFinder/issues/3) | 研究副 Agent | [R10 盲评设计](../research/R10-blind-review.md) 已复核，明确失败与缺失的分母 | 取得素材授权，锁定分组、时限和否决条件后试点。权重和效果均未实测 |
| [#4 H001 单轴转角](https://github.com/alanzhou001/ViewFinder/issues/4) | 主 Agent | [近轴反例](../research/R02-near-axis.md) 已独立复算。保留 [v0.1.0](../handoffs/H001.md) 精确共轴条件 | 待 A04 实机标定与 B04 前置完成，暂不显示角度 |
| [#5 A02–A08 设备能力](https://github.com/alanzhou001/ViewFinder/issues/5) | 工程副 Agent | [公开接口与验证矩阵](../engineering/ios-capabilities.md) | 14 Pro 预览已确认。下一步核对主摄照片和有声视频。A08 待独立样片及同步屏录 |
| [#6 R05 / B04 / C04 HUD](https://github.com/alanzhou001/ViewFinder/issues/6) | 工程交互、研究复核 | [两张参考及状态表](../engineering/hud.md) | 已补[合成向量](../research/R05-R07-validation.md)与回放。待 A04 标定及 T06 盲测 |
| [#9 B01–B10 拍照](https://github.com/alanzhou001/ViewFinder/issues/9) | 工程副 Agent、主 Agent | 三模式、点选跟踪、端侧候选比较、过期撤销、拍后检查和计时 | T01–T06 现场对照、多人交叉、标靶与离线测试 |
| [#10 C01–C08 运镜](https://github.com/alanzhou001/ViewFinder/issues/10) | 空间工程 | 直推与斜移合成回放，Debug 独立 AR 试录 | A08 未通过。真实路线与主体联动仍禁用 |
| [#11 D01–D09 集成](https://github.com/alanzhou001/ViewFinder/issues/11) | 工程副 Agent、主 Agent | 原件回读和恢复、手动锁、监看、调色副本 | 逐规格 T09–T12 验收，发布与分发未授权 |

保留 41 项 V3 CSV 原始基线。A–D 共 35 项的工程覆盖、测试类型与剩余条件见[试用记录](../engineering/V3-pilot.md)。E01–E06 仍属后续扩展。

## 决定记录

| 编号 | 决定 | 谁可改变及重新评估条件 |
| --- | --- | --- |
| D-001 | 主 Agent 统筹研究与工程两条线，每线由副 Agent 领导可复用的成员，独立评审报告给主 Agent | 主 Agent 按并发能力分批调度，不能合并作者和独立评审的证据 |
| D-002 | 核心仓库私有，权利保留。未来通用模块单独开源评估 | 项目所有者明确范围与许可后再处理 |
| D-003 | 准备阶段仅授权框架、文档与仓库。原有产品文件以 [6cf0d1b](https://github.com/alanzhou001/ViewFinder/commit/6cf0d1bfe2aac76fc9c84917f0b8987feab37bb8) 为基线 | 后续工程授权见 D-006 |
| D-004 | H001 v0.1.0 采纳为合成对照，禁止推断平移米数及双轴指令 | 近轴误差已复核。仍需实机坐标映射和转向证据，再由主 Agent 评审 |
| D-005 | R01 惩罚函数暂作对照，不进入默认推荐 | 取得经授权的成片盲测、耗时及失败率数据后复核 |
| D-006 | 用户于 2026-12-14 明确启动 V3 工程实现。自 `0aff616` 起允许按依赖修改 Swift、Xcode、必要配置和测试，第一项为 #1 A01 | 按任务复核。两类设备启动与权限恢复有记录后才开放 A02、A05 验收。H001 仍限合成对照，未获实机证据不得启用 |
| D-007 | 用户确认执行 A01–D09 全部 35 项。自 `aabad35` 起开展采集、存储、取景界面与后期开发，并行做构图、规划和空间工具的隔离实现与测试。14 Pro 可先试用开发构建 | 单机开发不替代两类机型验收。生产路径不启用未经验证的专业组合、空间指令、角度及新排序。TestFlight 只准备，分发和外发另行授权 |

## 首轮记录

研究负责人复算 R02，研究成员提交 R10，独立评审复核后通过[研究 PR #7](https://github.com/alanzhou001/ViewFinder/pull/7)。工程负责人实现权限服务与测试，工程成员整理真机表，主 Agent 完成入口、界面、工程配置和联调。独立评审指出后台切换时的旧请求问题，已改为点按时同步登记并在退后台时取消，增加回归用例。

## 取景试用记录

[e954a76](https://github.com/alanzhou001/ViewFinder/commit/e954a768ee064f0bc5d84dcb8efb728adc63121f) 实现取景试用版。工程负责人开发采集、参数和计时，成员分别负责原件、端侧规划与空间实验。研究负责人提交 R05–R07 合成预期，主 Agent 集成界面、感知、后期、签名与测试。独立复核发现原件替换、参数排队、跟踪器重建等风险，已加保护和回归测试。模拟器 87 项通过。未把真机预览推广为保存、录音或专业格式的通过证据。

下一项为 14 Pro 主摄照片及短有声录像的本地回读。用户选择拍摄对象并操作快门，核对方向、声音、原片与 HUD 隔离及权限恢复。未获素材授权不得取回照片、录音或视频。同步准备 A01 其余设备、A04 标靶和 A05–A08 试点。
