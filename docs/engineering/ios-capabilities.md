# iPhone 接口清单与真机验证

[工程工作台](README.md) · [开发计划 V3](../ViewFinder-Plan-V3.md) · [任务与验收](../ViewFinder-Tasks-V3.csv)

2026-12-14 核对了 Apple 开发者文档、iPhoneOS 27.2 SDK 公开头文件和仓库现有草稿。**尚无真机结果，A01–A08 均待核验。** 当前工程部署目标为 iOS 17.0。下文的版本表示系统开始提供对应符号。编译、运行时支持、实际拍摄与文件回读分别记录。

## 相机团队怎样使用这份表

1. 相机工程师先在两台实机上做 A01、A02。视觉工程师在 A01 后可独立做 A05。每次换镜头、设备格式、帧率、色彩、输出、变焦、防抖或介质，重新获取对应能力。
2. A03 为每个组合建立一行。先记录设备公开的候选，再核实提交配置后的活动连接、实际参数和可用编码，最后记录样片回读。权限被拒或会话未连接导致的空列表不能证明硬件受限。
3. A04 为每种输出建立画幅映射。执行 A06、A07 时同时保留无叠加原件和独立屏幕证据。A08 交由工程副 Agent 汇总并提交主 Agent 决策。
4. 原始素材只留在获准的测试位置。仓库只收脱敏配置、统计与证据编号。不要提交人像、位置、声音、设备序列号、系统日志中的完整路径或签名凭据。

## 1. 分层接口

| 工作项 | 公开入口与探测 | 不可用时的产品行为 |
| --- | --- | --- |
| A01 权限 | [AVFoundation 授权](https://developer.apple.com/documentation/avfoundation/requesting-authorization-to-capture-and-save-media)分别检查 `AVCaptureDevice.authorizationStatus(for:)` 的视频、音频状态。需要时请求，图库只添加走 `PHPhotoLibrary.requestAuthorization(for: .addOnly)`。 | 无相机时保留导入。无麦克风时需用户同意静音，不能作为有声验收。拒绝写图库时保留暂存，给出导出入口。 |
| A02 会话 | 参考 [AVCam](https://developer.apple.com/documentation/avfoundation/avcam-building-a-camera-app)。用 `AVCaptureSession` 串行组织设备输入、照片或电影输出、预览和可选分析输出。先检查 `canAddInput`、`canAddOutput`，成组配置后检查各连接是否活动。 | 记录被拒的输出类和原因。先移除分析支路重试，若采集规格不成立，恢复上一已知配置并提示。启动、停止和重配不阻塞界面。 |
| A03 镜头与格式 | [DiscoverySession](https://developer.apple.com/documentation/avfoundation/avcapturedevice/discoverysession) 分别查前后、物理和虚拟镜头。保留 `deviceType`、`position`、虚拟镜头组成与当前主镜头。逐个 [Format](https://developer.apple.com/documentation/avfoundation/avcapturedevice/format) 查像素子类型、帧时长范围、色彩及 `unsupportedCaptureOutputClasses`。 | 相同分辨率和帧率的不同格式分别验证。切换物理镜头或虚拟设备切换主镜头后撤销旧标定，检查参数锁与格式。 |
| A04 旋转与几何 | [RotationCoordinator](https://developer.apple.com/documentation/avfoundation/avcapturedevice/rotationcoordinator) 分开读取采集与预览角度。[AVCaptureConnection](https://developer.apple.com/documentation/avfoundation/avcaptureconnection) 校验旋转、镜像、防抖、内参传递。记录实际角度、镜像、画幅、裁切和生效防抖。 | 只有二维位置可信时显示位置偏差。内参或有效视场不明时禁用角度。映射过期时暂停箭头，禁止用屏幕宽高代替成片宽高。 |
| A05 空间定位 | [ARWorldTrackingConfiguration](https://developer.apple.com/documentation/arkit/arworldtrackingconfiguration) 检查 `isSupported`。从 [ARCamera](https://developer.apple.com/documentation/arkit/arcamera) 获取 `transform`、`intrinsics` 和 `trackingState`。地面锚点单独验证。[Core Motion](https://developer.apple.com/documentation/coremotion/cmmotionmanager) 先查 `isDeviceMotionAvailable` 再看实际样本。 | 姿态不能单独给出可信的米制位移。定位不足时移除空间门、距离与过门计数，保留独立可信的二维引导。重定位后核对空间版本。 |
| B01–B04 主体分析 | [VNTrackObjectRequest](https://developer.apple.com/documentation/vision/vntrackobjectrequest) 配合序列处理器作为 iOS 17 候选。iOS 18 起可另测 [TrackObjectRequest](https://developer.apple.com/documentation/vision/trackobjectrequest)。分析仅消费最新可用帧，记录观测时刻、临时主体编号和置信度。 | 丢跟后清除相关指令，不给邻近人物换上旧编号。按 [TN2445](https://developer.apple.com/library/archive/technotes/tn2445/_index.html) 记录丢帧原因。采集优先，先限制分析负载。 |
| B06 语义规划 | iOS 26 起按 [SystemLanguageModel](https://developer.apple.com/documentation/foundationmodels/systemlanguagemodel) 的 `availability`、语言与用途检查。按 [图像输入要求](https://developer.apple.com/documentation/foundationmodels/analyzing-images-with-multimodal-prompting) 单独判定视觉输入能力。 | 文本可用时仅处理摘要，模型不可用则使用本地规则。Quick 与录制中默认零次大模型请求，不自动改用云端。 |
| B09、D06 保存与恢复 | 照片按 `AVCapturePhotoSettings.uniqueID` 关联请求和回调，录像另建任务号。先读文件，再用 [PHAssetCreationRequest](https://developer.apple.com/documentation/photos/phassetcreationrequest) 提交配套资源。 | 部分成功保留已有资源。检查写入完成和入库结果后才清理。仅添加权限不能用来随意读取图库内容，验收可用暂存文件和测试者主动导出的原件。 |
| D04、D05 监看与调色 | Core Image 与 Metal 处理预览或编辑副本。DNG 走 [CIRAWFilter](https://developer.apple.com/documentation/coreimage/cirawfilter) 原始解码，确认 `outputImage` 有效且能实际渲染，结合 `nativeSize`、方向与元数据复核。只拿到 `previewImage` 时标记仅预览。色彩转换、编辑参数、屏幕 HUD 分开。 | 解码失败明确标记仅预览或不可用。强色偏测试 LUT 与角标不能进入原件。调色副本必须显式另存。 |

## 2. 组合探测顺序

### 照片与 DNG

| 类型 | 检查点 | 退出条件 |
| --- | --- | --- |
| JPEG、HEIC | 会话接入后查询 [AVCapturePhotoOutput](https://developer.apple.com/documentation/avfoundation/avcapturephotooutput) 的 `availablePhotoFileTypes`、`availablePhotoCodecTypes`、`supportedPhotoCodecTypes(for:)`。按当前格式 [supportedMaxPhotoDimensions](https://developer.apple.com/documentation/avfoundation/avcapturedevice/format/supportedmaxphotodimensions) 选择输出与单次请求的尺寸上限。 | 容器、编码、尺寸三者不兼容时不创建请求。按最终回读记录实际像素，不能凭尺寸上限标注已交付分辨率。 |
| Bayer RAW | 取 `availableRawPhotoPixelFormatTypes` 与 `supportedRawPhotoPixelFormatTypes(for: .dng)` 交集，以 `isBayerRAWPixelFormat` 过滤。按 SDK 要求，`photoQualityPrioritization` 为 `.speed`，设备变焦和拍照连接的 `videoScaleAndCropFactor` 均为 1，拍摄期间保持不变。 | 不满足时标出冲突。用户确认复位或切换后，再计算成片范围与构图。禁止以 ProRAW 替代。 |
| Apple ProRAW | [Apple RAW 采集指南](https://developer.apple.com/documentation/avfoundation/capturing-photos-in-raw-and-apple-proraw-formats)要求先检查 `isAppleProRAWSupported`，再启用 `isAppleProRAWEnabled` 并重新枚举，以 `isAppleProRAWPixelFormat` 分类，核对 DNG 兼容性。ProRAW 是经过处理的线性 DNG。 | ProRAW 与 Live Photo 互斥。切镜后重新探测。DNG 文件后缀不能证明原始像素类型。 |
| RAW 加伴随图 | 两种 RAW 分开与 JPEG、HEIC 逐一配对。单次请求分别接收并关联原始和处理后资源，在最终回调核对数量。 | 少一份标记部分成功并保留另一份。缩略图与伴随图分别记录。 |
| 后续扩展 | 24 MP 的 5712×4284 交付单测 [延迟照片处理](https://developer.apple.com/documentation/avfoundation/avcapturephotooutput/isautodeferredphotodeliverysupported)及代理文件。另测 [Live Photo](https://developer.apple.com/documentation/avfoundation/avcapturephotooutput/islivephotocapturesupported)、深度、包围曝光。 | 同会话挂载电影文件输出会影响 Live Photo 支持，改为单独照片配置。没有最终成片不得把代理图作为 24 MP 验收。 |

### 视频、色彩与存储

1. **先选输入。** 在目标输入的全部格式中保留分辨率、像素子类型、位深、采样、`videoSupportedFrameRateRanges`、`supportedColorSpaces`、防抖与各输出类兼容性。用精确帧时长检查帧率，包括 30000/1001 fps 等候选。不要把格式键相同的全部候选提前合并。
2. **再提交配置。** 在会话重配期间按需选择输入优先、关闭自动广色域重配，设备加配置锁后设置 `activeFormat`、合法的 `activeColorSpace` 和帧时长。提交后读回生效值。先测录像本身，再挂载分析输出复测。
3. **最后验证编码。** 对 `AVCaptureMovieFileOutput` 实查 [availableVideoCodecTypes](https://developer.apple.com/documentation/avfoundation/avcapturemoviefileoutput/availablevideocodectypes) 与连接支持的输出键，验证具体设置。自定义写入用 [AVAssetWriter](https://developer.apple.com/documentation/avfoundation/avassetwriter) 的可应用设置和可添加输入检查，并独立完成试录。两条路径的结果不可互推。
4. **回读素材。** 采集结果以文件轨道、格式描述、色彩附件、变换矩阵、帧时间戳、音轨及完整播放为依据。HDR、Log、Log 2 的回读若缺乏足以辨别的元数据，保留待核验状态并增加可识别的专业读片工具复核。未验证时不承诺格式。

| 待查组合 | 探测及冲突 |
| --- | --- |
| SDR、P3、HLG HDR | 分别检查支持色彩与 HDR 条件。H.264、HEVC 以活动连接实际报告为准。改变防抖、帧率或分析输出后检查分辨率、画幅及色彩。 |
| [Apple Log](https://developer.apple.com/documentation/avfoundation/avcapturecolorspace/applelog) 与 [Apple Log 2](https://developer.apple.com/documentation/avfoundation/avcapturecolorspace/applelog2) | 色彩空间符号分别从 iOS 17、26 提供。两者均限制同设备的照片采集。切回照片时恢复合法色彩、格式与输出，确认照片连接 `isActive` 并试拍。监看 LUT 独立。 |
| ProRes 422 系列 | 依 [TN3104](https://developer.apple.com/documentation/technotes/tn3104-recording-video-in-apple-prores) 优先检查 10 位 4:2:2 输入。分开核实 Proxy、LT、422、HQ 和色彩组合。枚举值、可播放和可编码分别记录。 |
| [ProRes RAW](https://developer.apple.com/documentation/avfoundation/avvideocodectype/proresraw) 与 [RAW HQ](https://developer.apple.com/documentation/avfoundation/avvideocodectype/proresrawhq) | E04 候选。iOS 26 起存在编码符号。核实 Bayer 输入、输出和介质，回读 RAW 标识及防抖、畸变校正元数据。不能从 ProRes 422 或静态 DNG 相互推论。 |
| 外接存储 | E04 先查 [AVExternalStorageDeviceDiscoverySession](https://developer.apple.com/documentation/avfoundation/avexternalstoragedevicediscoverysession) 的 `isSupported`，再核对 [外盘](https://developer.apple.com/documentation/avfoundation/avexternalstoragedevice) 授权、连接、`freeSize` 与可写 URL。iOS 27 起查 `reasonsNotRecommendedForCaptureUse`，此前查 `isNotRecommendedForCaptureUse`。压测持续写入、满盘、掉盘和恢复，禁止无提示切盘。 |
| 空间及电影效果 | E03 独立核验。iOS 18 起查 [空间视频](https://developer.apple.com/documentation/avfoundation/avcapturemoviefileoutput/isspatialvideocapturesupported) 的格式和输出。iOS 26 起查 [电影效果采集](https://developer.apple.com/documentation/avfoundation/avcapturedevice/format/iscinematicvideocapturesupported)，iOS 27 起另查 [电影元数据](https://developer.apple.com/documentation/avfoundation/avcapturedevice/format/iscinematicvideometadatacapturesupported)。空间照片另立项核查。三维 HUD 只表达走位，不要求成片为立体视频。 |

### 参数控制

- 先查 `isExposureModeSupported` 与 `activeFormat` 的 ISO、曝光时间范围。视频再受活动帧时长约束。EV 补偿与全手动测光差分开。用户确认后写入，回读实际参数及帧率。确认前若设备配置或锁定已变，废弃建议。
- 光圈初始只读 `lensAperture`。iOS 27 起检查格式的 `minLensAperture`、`maxLensAperture` 与建议档位。只有范围可调、[三参数组合](https://developer.apple.com/documentation/avfoundation/avcapturedevice/format/supportsexposuremodecustom%28lensaperture%3Aduration%3Aiso%3A%29)通过且用户允许时才调用 [自定义曝光](https://developer.apple.com/documentation/avfoundation/avcapturedevice/setexposuremodecustom%28lensaperture%3Aduration%3Aiso%3Acompletionhandler%3A%29)。固定光圈上自动与锁定组合也可能通过，不能仅凭返回真就打开滑条。
- 对焦、测光点、白平衡分别检查 `isFocusModeSupported`、`isFocusPointOfInterestSupported`、`isExposurePointOfInterestSupported` 和 `isWhiteBalanceModeSupported`。写手动焦点或白平衡增益另查自定义锁支持与合法范围。主体跟踪不改变用户的对焦锁。

## 3. 三维录制的两条实测路线

**A06 由 ARKit 提供相机画面。** 在具体配置类 `ARWorldTrackingConfiguration` 上检查 [supportedVideoFormats](https://developer.apple.com/documentation/arkit/arconfiguration/supportedvideoformats)。首选后置主摄、1080p、30 fps、SDR。若该组合未提供，记录原请求与真实候选的差异。使用 [ARFrame](https://developer.apple.com/documentation/arkit/arframe) 的 `capturedImage` 和时间戳，单独渲染 HUD。开启 [providesAudioData](https://developer.apple.com/documentation/arkit/arconfiguration/providesaudiodata) 并接收 [音频回调](https://developer.apple.com/documentation/arkit/arsessionobserver/session%28_%3Adidoutputaudiosamplebuffer%3A%29)。写入前核实视频时钟与音频 PTS 的对应关系，映射到同一时间轴。录制首尾做可见、可听的同步动作，回读起始偏移和漂移。

**A07 由 AVFoundation 保留专业采集。** 按目标配置添加分析支路，先测二维跟踪，再验证基于视觉和惯性观测的位置、尺度和漂移。不要假设单独的 ARSession 能同时占有同一镜头。若位姿不可靠，保留原规格和可信的二维提示。改用已验证的三维配置需在录制前由用户选择。录像期间不为引导静默改格式。

**A04 对接 H001 v0.1.0。** 按 [R02 提案](../research/R02-geometry.md)，标靶记录以方向校正且去镜像后的成片可见画幅为准，左上为原点，横向向右、纵向向下，主体中心归一化。原始分析帧到成片、成片到预览分别映射，记录镜像、裁切和动态防抖误差。前置镜像仅在对应显示变换中应用一次。按 [HUD 规范](hud.md) 对照提示的实际动作方向。现有 [Info.plist](../../Config/Info.plist) 仅声明竖屏界面，须单独检查横握拍摄方向、横屏界面范围与回读结果。

## 4. 真机矩阵与证据

下表为测试队列。先选普通机与具备 Log 候选的 Pro 机各一台，再按测试需求补齐系统版本和额外设备。每行需按真实设备、系统、镜头及规格拆分。以下四个结果栏只允许填写「待验证」「接口未提供」「失败」「通过」。权限拒绝、未测和环境不充分须记录原因。大模型并发仅在隔离测试下评估，正常录制策略仍为零次调用。

| 设备与组合候选 | 采集 | 二维 HUD | 三维门 | 大模型共存 |
| --- | --- | --- | --- | --- |
| 两类机型，前后各镜头，JPEG 或 HEIC | 待验证 | 待验证 | 待验证 | 待验证 |
| 两类机型，物理镜头，Bayer RAW 单存及双存 | 待验证 | 待验证 | 待验证 | 待验证 |
| Pro 候选机，ProRAW 单存及双存 | 待验证 | 待验证 | 待验证 | 待验证 |
| 两类机型，AR 路线，主摄 1080p30 SDR 有声 | 待验证 | 待验证 | 待验证 | 待验证 |
| 两类机型，专业路线，主摄同规格及 HLG 候选 | 待验证 | 待验证 | 待验证 | 待验证 |
| Pro 候选机，Log 或 Log 2，各可用编码与介质 | 待验证 | 待验证 | 待验证 | 待验证 |

**每个实测记录应包含**匿名设备标识、机型、iOS 版本、应用提交、镜头类型、配置版本、请求值与回读值、输入子类型、帧时长、尺寸、编码与色彩、音频、防抖、变焦、介质、分析状态、冷热机、四项结果、失败阶段、证据编号与复测人。照片的三维门一栏仅探测组合可用性，不能用于录像验收。

| 任务与用例 | 前置 | 完成所需证据 |
| --- | --- | --- |
| A01 · T12 | 无 | 两台实机的系统、签名和启动记录，摄像头、麦克风、运动与图库仅添加的正常、拒绝、恢复结果。[权限页](A01-device-check.md) 仅检查活动授权。运动样本可用性仍需另行留证。 |
| A02 · T09 | A01 | 同一后置主摄的照片、有声 MOV、方向、音轨、可播放状态和保存回执。 |
| A03 · T09 | A02 | 逐镜头候选列表、已提交的有效组合和实拍结果分别列出，含 RAW、Log、光圈、编码、存储限制和被拒项。 |
| A04 · T02 | A02 | 横竖握持、前置镜像、变焦与裁切的标靶对照。暂按转角误差不超过 2°、横纵误差各不超过 5%、稳定 0.4 秒仅反馈一次复核。 |
| A05 · T07 | A01 | 平地四米路线重复三次，逐次列终点误差和中断记录。暂以误差不超过 0.25 米复核。 |
| A06 · T07、T09 | A02、A05 | 同一试次的有声原件、独立 HUD 屏幕记录、时间轴检查和定位记录。原件可播放且无测试门。 |
| A07 · T09、T10 | A03、A04 | 照片和视频逐项检查互切与恢复。宣称可用的视频组合在 HUD 开、关各录十分钟，记录温度、耗电、掉帧和音画同步。暂以偏差不超过 80 ms、相对基线掉帧率增幅不超过 0.5 个百分点复核。 |
| A08 · T07、T09 | A06、A07 | 逐项给出路径、限制、试次与证据编号。至少一组真实有声录像与空间引导同时成立才可让 M2 进入实现。仅有排练则保持阻塞，可继续离线及二维工作。 |

## 5. 维护提示

- [CameraTypes.swift](../../ViewFinder/Capture/CameraTypes.swift) 是可表达的类型集合。[MovieFormats.swift](../../ViewFinder/Capture/MovieFormats.swift) 当前按整数帧率生成候选，并按尺寸、帧率、色彩和采样折叠部分格式。A03 探测保留原始候选，检查 8/10 位差别、非整数帧率与输出冲突。
- [CaptureWriter.swift](../../ViewFinder/Capture/CaptureWriter.swift) 已有暂存、资源组合和导入草稿。延迟照片代理、原件回读、重启恢复、外盘及 AR 音视频封装须分别验证。不要把草稿当作测试通过。
- 本次交叉核对了 iPhoneOS 27.2 SDK 的 AVFoundation 公开头文件 `AVCapturePhotoOutput.h` 的请求约束，`AVCaptureDevice.h` 的光圈、优先模式及格式约束，`AVVideoSettings.h` 的编码可用性和 `AVExternalStorageDevice.h` 的外盘建议。SDK 升级后复核限制，改动此页并附新测试记录。数值阈值均来自 V3 的首轮目标。
