# MobileCode ↔ MobileCore 本地优先交接与执行路线

日期：2026-08-07

目标：完成 MobileCoreClient v2、Android 实体机双 App、真实本地多模态、联动调节与 ActionEvidence 闭环。MobileCore 只负责本地推理；MobileCode 始终负责编排、Phone Use、交易风险、审批和证据。

## 1. 新任务操作规则

1. 先完成本地代码、测试、构建和实体机验收，最后再处理 GitHub 合并、Actions 和 Release。
2. 不得用 Android Emulator 结果替代 Android 实体机结果。
3. 不得把泛用视觉模型的成功调用描述成 Qwen2.5-Omni 验收或广泛准确率结论。
4. `localOnly` 的图片、音频、文本不得回退到云端。
5. 原始对话、图片、音频、Cookie、Token、验证码、凭据和本机绝对路径不得进入证据、日志或提交。
6. MobileCore 不得获得点击、输入、登录、审批、支付或下单接口。
7. MobileCore 仓库现有未跟踪 `experiments/` 目录属于用户内容。不得删除、清理、覆盖或纳入无关提交。
8. 当前 GitHub PR #46 已存在且检查已完成。在实体机本地验收前，不触发新的 GitHub 构建，不合并，不发布新版。

## 2. 仓库与构建基线

### MobileCode

- 仓库：当前仓库。
- 工作分支：`codex/mobilecore-attachment-reactivation`。
- 当前提交：`422c251e706798d2be73fef25ec6f6d142aa6202`。
- 基线分支：`main-dev`，当前基线提交 `5ac3090`。
- 远端分支与当前提交一致。
- GitHub PR：[Harzva/mobilecode#46](https://github.com/Harzva/mobilecode/pull/46)。状态为 Open、mergeable、CLEAN；现有检查均已通过。按本交接规则暂不合并。
- 本地 Pure Debug APK：`mobile_agent/build/app/outputs/flutter-apk/app-pure-debug.apk`。
  - 版本：`0.1.78+68`。
  - SHA-256：`eeb22d81cb53903bc5342c9a38f9328d670d53ce7718deef02e2c210e41172ef`。
- 本地 AndroidTest APK：`mobile_agent/build/app/outputs/apk/androidTest/pure/debug/app-pure-debug-androidTest.apk`。
  - SHA-256：`967847cbfac116ae30f59297d495f73eac763eea310df96e3c6bfe9406c47144`。
- 两个 APK 均通过 APK Signature Scheme v2 校验。

### MobileCore

- 相邻仓库：`../MobileCore`。
- 工作分支：`codex/rc7-omni-lifecycle-ui`。
- 当前提交：`3098ca08`。
- 基线分支：`main`，当前基线提交 `3688efed`。
- 当前源码版本：`0.1.4-rc7`，version code `11`。
- 本地 Debug APK：`../MobileCore/android-app/app/build/outputs/apk/debug/app-debug.apk`。
  - SHA-256：`459d9d624b1b6586d51504a49926d1df8db38aab8e8378d4ca1949c2340fb3cc`。
- 本地 AndroidTest APK：`../MobileCore/android-app/app/build/outputs/apk/androidTest/debug/app-debug-androidTest.apk`。
  - SHA-256：`42ae86aa469fc77b9ffe6ce28e1e246b8dee17d65823cc790b035decf80d665b`。
- 两个 APK 均通过 APK Signature Scheme v2 校验。
- 当前 debug 证书 SHA-256：`3055a47db8714fd318beb97b983045af4c608bf7fdb688a5e7e15457307b562a`。实体机执行前必须对本次实际使用的三个 APK 重新计算并显式传给 runner，不能只照抄本快照。

### 当前设备

- [x] Android Emulator 可用：`emulator-5554`。
- [ ] Android 实体机可用。
  - 2026-08-07 `adb devices -l` 仅发现 Emulator。
  - 这是当前 P0 实体机验收的唯一硬件阻塞项。

## 3. P0/P1 完成矩阵

### P0-A：统一 MobileCoreClient v2

- [x] 生产代码不再写死 `qwen2.5-0.5b`。
  - 证据：`mobile_agent/lib` 搜索无该模型名称；测试和历史 QA 文档允许保留受控模型名。
- [x] 从 MobileCore 协商 protocol v2，并读取当前模型、服务版本、运行后端、runtime revision、量化版本和 capabilities。
  - 实现：`mobile_agent/lib/services/tuima_provider_service.dart`。
- [x] 读取模型列表、artifact 状态、内存/存储预检、recommendations 和性能 metrics。
- [x] 使用 public `model_id` 完成加载、卸载和切换。
- [x] 跨模型切换使用一致 runtime snapshot、切换前内存预检、旧快照校验和精确 active model 确认。
- [x] Android `background_restricted` 和协议不兼容状态 fail closed。
- [x] 本地代码回归通过。
  - 2026-08-07 MobileCode 定向测试 88 项通过。
  - 2026-08-07 MobileCode 全量 Flutter 测试 583 项通过。
  - 2026-08-07 变更入口静态分析无 error；大型页面仍有历史 warning/info 技术债，不属于本轮新增错误。
- [ ] 在 Android 实体机上重新证明完整 v2 控制链。

结论：MobileCode 代码和 Emulator 契约层已完成；实体机集成验收仍开放。

### P0-B：Android 实体机双 App 验收

- [x] 本地 runner 已覆盖三个 APK 安装、签名固定、30 个受控任务、离线状态观察与恢复、buffered/SSE、模型切换、进程重启、低内存、后台限制恢复、温升和脱敏证据。
  - 实现：`scripts/run_mobilecore_dual_app_qa.py`。
- [x] runner 主机测试 16 项通过。
  - 2026-08-07 `python3 scripts/test_run_mobilecore_dual_app_qa.py`：16/16。
- [x] Android Emulator 已完成 30/30 双 App 任务和模型切换等非实体机证据。
  - 证据：`docs/mobilecore-dual-app-qa.md`。
- [ ] 同一台 Android 实体机安装 MobileCore、MobileCode 和 MobileCode AndroidTest APK。
- [ ] 实体机完成 15 buffered + 15 SSE 本地任务，且全部在可验证的飞行模式窗口执行。
- [ ] 实体机完成 MobileCore 进程重启和模型恢复。
- [ ] 实体机完成 `background_restricted → recovering → ready`。
- [ ] 实体机完成两个真实本地模型的切换并恢复主模型。
- [ ] 实体机接受 `RUNNING_LOW`，且 MobileCore 保持 model-ready。
- [ ] 实体机持续本地推理至少 900 秒并保存数值化温度/thermal status 汇总。
- [ ] 审查截图、脱敏 logcat、manifest 和 artifact 哈希。

结论：验收工具已完成；实体机结果未完成，不能宣称 P0-B 通过。

### P0-C：真正的本地多模态链路

- [x] 图片和音频入口由当前 `/health.capabilities` 决定。
- [x] 选中附件后若外部切换到文本模型，MobileCode 可以检查完整 verified Omni pair，重新激活后再次核对实时 capability。
- [x] 图片通过 `image_url` data URI、音频通过 `input_audio` 在内存中构造，仅发送到 `127.0.0.1`。
- [x] 附件不进入聊天持久化或 ActionEvidence。
- [x] `localOnly` 缺能力或推理失败时返回 `local_only_media`，不向云端上传。
- [x] Emulator 上通过泛用 GGUF/mmproj 的真实跨 App 图片链和两例非坍缩检查。
- [ ] 在兼容实体机上由 MobileCore 安装并校验完整 Qwen2.5-Omni pair。
- [ ] 实体机 `/health` 同时报告 verified main/mmproj、`image_input=true` 和 `audio_input=true`。
- [ ] 实体机断网完成 runner 的全部图片和音频受控用例。
- [ ] 完成峰值内存、取消、低内存、后台恢复和 15 分钟温升验收。

结论：协议、UI、附件桥和 fail-closed 已完成；verified Omni 实体机链未完成。

### P1-A：联动调节策略

- [x] 隐私标记或明确离线状态强制 MobileCore；本地不可用时 fail closed。
- [x] 温度或内存压力将上下文压到最多 2048，并选择最小安全推荐模型。
- [x] 压力切换使用 `switchModelWithPreflight`，并记录 `adaptive_pressure_switch` 控制证据。
- [x] 最新请求 decode rate 不可用时使用 MobileCore 已完成请求的平均速率，限制下一次输出预算。
- [x] 图片/语音任务只选择具备实时 capability 的本地模型；允许 verified Omni 重激活。
- [x] 长文本、Agent 或复杂推理切云前显示一次性审批；拒绝后保持本地或取消。
- [x] Phone Use 的执行权保留在 MobileCode 的 `DeviceAutomationProvider`、审批和 ActionEvidence 中。
- [ ] 在实体机压力、后台和 verified Omni 场景中验证实际策略切换。
- [ ] 用受控 Phone Use 任务证明 MobileCore 只参与页面理解/方案生成，不能直接执行动作。

### P1-B：MobileCore 推理 ActionEvidence

- [x] 保存模型 ID、运行位置、服务版本、runtime/backend/quantization、耗时、tokens/s、capability snapshot、策略和脱敏状态。
- [x] 不保存 prompt、回复正文、图片、音频、data URI 或凭据。
- [x] MobileCore 推理证据和设备操作证据通过 ID 双向关联。
  - 实现：`mobile_agent/lib/core/evidence/action_evidence_store.dart` 与 `mobile_agent/lib/screens/home_screen.dart`。
- [x] 手动模型控制和自适应压力切换均产生脱敏控制证据。
- [ ] 实体机执行后抽查实际序列化证据和 artifact 关联。

## 4. 本地验证命令

所有命令均从对应仓库本地执行。不要在这一阶段触发 GitHub workflow。

### 4.1 MobileCode

```bash
cd mobile_agent
flutter test --reporter compact
dart analyze lib/services/tuima_provider_service.dart \
  lib/services/mobilecore_adaptive_policy.dart \
  lib/screens/home_screen.dart
flutter build apk --debug --flavor pure
cd android
./gradlew app:assemblePureDebugAndroidTest
```

验收：测试全部通过；analyzer 无 error；两个 APK 存在；`apksigner verify --verbose --print-certs` 报告 v2 为 true。

### 4.2 MobileCore

```bash
cd ../MobileCore/android-app
./gradlew :app:testDebugUnitTest --no-daemon
./gradlew :app:lintDebug :app:assembleDebug :app:assembleDebugAndroidTest --no-daemon
```

2026-08-07 当前证据：155 项 JVM 测试通过，0 failure，0 error；rc7 Debug APK 已构建并通过 v2 签名校验。

### 4.3 Runner 自测

```bash
python3 scripts/test_run_mobilecore_dual_app_qa.py
```

验收：16 项通过。

## 5. 实体机执行顺序

### Gate 0：准备但不改变系统授权

- [ ] 连接一台被 Android 属性识别为 physical 的专用测试手机。
- [ ] 用户手动开启开发者选项、USB 调试、MobileCode 无障碍权限和必要后台权限。
- [ ] 不通过 ADB 写 Android secure settings 来伪造正式 App 授权。
- [ ] 设备有足够内存、存储和 Wi-Fi 条件；以 MobileCore `/mobilecore/omni/status` 的实时 preflight 为准。
- [ ] 准备两个可加载本地模型，满足强制模型切换。
- [ ] 分别重新计算三个本次构建 APK 的 SHA-256 和证书 SHA-256。
- [ ] 模型或凭据的本机位置只作为命令行输入，不写入交接、manifest 或提交。

### Gate 1：先跑文本与生命周期实体机闭环

```bash
python3 scripts/run_mobilecore_dual_app_qa.py \
  --serial <physical-android-serial> \
  --model-file <controlled-gguf> \
  --expected-mobilecore-cert-sha256 <64-hex-fingerprint> \
  --expected-mobilecode-cert-sha256 <64-hex-fingerprint> \
  --expected-mobilecode-test-cert-sha256 <64-hex-fingerprint> \
  --require-model-switch \
  --require-physical-device \
  --require-background-recovery \
  --require-thermal \
  --thermal-duration-seconds 900 \
  --thermal-sample-seconds 15
```

必须同时满足：

- `status=passed`。
- `physical_device_required=true`，且属性分类不是 Emulator。
- `controlled_tasks=30`，15 buffered 与 15 SSE 全部成功。
- 飞行模式开启和恢复均被读取确认，`offline_during_tasks=true`。
- `model_switch.status=passed`。
- low-memory、background recovery 和 thermal workload 全部通过。
- thermal duration 不少于 900 秒。
- MobileCore 重启后恢复 model-ready。
- 三个 APK 的签名和哈希与输入一致。
- sanitized logcat 无 App fatal、ANR、OOM 或 SIGABRT。

### Gate 2：再跑 verified Omni 实体机闭环

先在 MobileCore 可见界面由用户完成 consent、license 确认、Wi-Fi-only 下载、verify 和 load。MobileCode 不得代替用户提交 consent。

```bash
python3 scripts/run_mobilecore_dual_app_qa.py \
  --serial <physical-android-serial> \
  --expected-mobilecore-cert-sha256 <64-hex-fingerprint> \
  --expected-mobilecode-cert-sha256 <64-hex-fingerprint> \
  --expected-mobilecode-test-cert-sha256 <64-hex-fingerprint> \
  --require-model-switch \
  --require-physical-device \
  --require-background-recovery \
  --require-thermal \
  --thermal-duration-seconds 900 \
  --require-verified-omni
```

除 Gate 1 外还必须满足：main/mmproj 都是 verified；image/audio capability 都为 true；四个受控图片/音频任务全部断网通过；原始媒体、prompt 和回复不出现在 evidence 或 logcat。

## 6. 证据审查与发布门禁

实体机 runner 通过后仍需人工审查：

- [ ] `manifest.json` 不含 serial 原值、设备型号原值、本机路径、模型文件名、prompt、回复或媒体。
- [ ] `final-screen.png` 不含账号、通知正文、验证码或个人状态栏信息。
- [ ] `logcat-sanitized.txt` 不含 Token、Cookie、Authorization、data URI、prompt 或回复。
- [ ] APK/model/artifact 哈希可复算。
- [ ] ActionEvidence 只有安全 metadata 和关联 ID。
- [ ] 文档将 Emulator、debug APK、实体机、verified Omni、准确率和 Release 证据分开陈述。

只有以上本地门禁全部通过后，才能进入 GitHub 阶段：更新 `docs/mobilecore-dual-app-qa.md`、提交脱敏证据摘要、决定如何收口 PR #46、运行远端 CI、合并，再评估是否创建新版本和上传 APK。

## 7. 当前不得宣称的能力

- Android 实体机双 App 已通过。
- Qwen2.5-Omni-3B 已在手机稳定运行。
- 本地图像或语音准确率已达生产标准。
- 自动点外卖、真实登录、支付或下单已验收。
- iOS 本地多模态已完成。
- 当前 debug APK 是新的正式 Release。

## 8. 新任务首轮提示词

```text
阅读 AGENTS.md 和 docs/mobilecore-mobilecode-next-thread-handoff.md，继续 MobileCode ↔ MobileCore 的本地优先验收。先核对两个仓库分支、提交、未跟踪文件、APK 哈希、签名和 adb 设备分类。不要触发 GitHub Actions，不要合并 PR，不要创建 Release。若只有 Emulator，继续完成可证明的本地审查并明确实体机硬件阻塞；不得把 Emulator 结果计为实体机通过。连接实体机后，严格按 Gate 1 运行 30 项双 App、断网、SSE、重启、后台恢复、模型切换、RUNNING_LOW 和 900 秒温升，再按 Gate 2 运行 verified Omni 图片/音频。保留 MobileCore 未跟踪 experiments/，不记录原始对话、媒体、凭据或本机路径。MobileCore 只能推理；所有 Phone Use、登录、交易审批、点击和证据控制继续由 MobileCode 执行。
```

## 9. 完成定义

本路线只有在下列条件全部有当前证据时才能关闭：

- [ ] MobileCoreClient v2 在实体机读取、控制和切换真实 MobileCore runtime。
- [ ] 30 个实体机双 App 任务以及全部生命周期、离线、低内存、后台和温升门禁通过。
- [ ] verified Omni 实体机图片与音频 local-only 门禁通过。
- [ ] 联动策略在实体机产生预期模型选择和脱敏 ActionEvidence。
- [ ] MobileCore 无任何设备动作、登录、审批或交易执行入口。
- [ ] 本地证据人工审查通过。
- [ ] 最后完成 GitHub 合并、远端构建和需要的新 Release。

## 10. 2026-08-22/23 DSH Flash Vision 本地升级检查点

本检查点不改变 Gate 1 / Gate 2 的完成定义，也不把云视觉结果计入
verified Omni 或 Android 实体机证据。

- MobileCode 的 Agent 编排仍由现有 MobileCode runtime 承担；未把 App
  整体迁移为 DSH。复用了 DSH/Cordis 的宿主凭据与客户端控制面分离原则。
- 本机 DSH Web profile 曾用无凭据 catalog 条目完成 Flash Vision
  `text + image` 组合 dry-run；真实端点 smoke 返回 402 后已从常用 profile
  回滚，避免把未验证模型留在持久宿主目录。该 DSH session 未接入
  MobileCode 的动作面。
- `DeepSeek Auto` 将普通文本发给 `deepseek-v4-flash`，复杂/长上下文与
  视觉派生判断发给 `deepseek-v4-pro`，单次图片观察固定使用
  `deepseek-v4-flash-vision-exp`。
- 图片选择不触发上传。每个图片链必须由 MobileCode 显示一次性审批；
  拒绝、离线、local-only、过期或重复审批均 fail closed。
- 视觉观察只返回结构化事实，不暴露 tools、DSH session、shell 或 Phone
  Use。可见文字被标记为不可信数据，不能当作点击、登录、交易或审批指令。
- 视觉传输支持用户自有 direct endpoint 和 managed relay。managed relay
  仅接收 Relay token；DeepSeek provider key 保留在宿主环境，不进入 App。
- Relay 对视觉模型执行额外收口：仅允许单张内联 PNG/JPEG/WebP/GIF、
  text、非流式和有界输出；tools/function 与额外协议字段在上游 I/O 前拒绝。
- MobileCode 与 Relay 现在都核对图片文件头和声明 MIME；伪装格式在任何
  provider I/O 前拒绝。视觉端点还拒绝 URL user-info、query 和 fragment，
  避免凭据内嵌与路径拼接歧义。
- Relay 的 `POST /v1/capabilities` 只返回无凭据能力文档。视觉默认关闭，
  宿主必须在真实 provider smoke 通过后显式设置
  `DEEPSEEK_VISION_ENABLED=true`。MobileCode 在文件选择前和上传前各检查
  一次；provider endpoint 也独立拒绝关闭状态，改造客户端不能绕过。
- ActionEvidence 只保存模型、传输类型、大小、MIME、计数、摘要哈希和脱敏
  状态；不保存原始 prompt、回复、图片、文件名、凭据、URL 或本机路径。
- 本地验证：Flutter 全量 `594/594`；Relay 与探针 Node 契约测试 `14/14`；
  视觉与路由定向测试 `20/20`；双 App runner 主机测试 `16/16`；变更服务
  静态分析无 error；Pure/DevHarness Debug 与两个 AndroidTest APK 均构建
  成功；敏感信息扫描 0 findings。Flutter `integration_test` 暴露的旧动态
  AndroidX runner 已通过只在依赖存在时生效的 constraint 对齐到 `1.6.2`，
  没有新增一条独立的生产 runtime 依赖。
- 已加入 App 级本地 Fake Relay 集成回归，并在专用 API 36 Emulator 上
  `3/3` 通过，crash buffer 为 0：能力关闭时只允许一次 capability 检查，
  picker 调用为 0、provider 上传为 0；同一一次性审批首次上传成功后，重放
  被 `cloud_media_approval_required` 拒绝，provider 请求数保持为 1；PNG
  文件头伪装成 JPEG 时在打开 Relay 连接前由
  `media_signature_mismatch` 拒绝，capability/provider/unexpected 请求均为
  0。Fake Relay 只排空请求体并保留计数，不保存请求内容；测试只使用合成
  图片签名和合成结构化响应。该结果为 non-counting regression，Gate 1 / 2
  credit 均为 none。
- DeepSeek 官方端点的安全准入探针复测返回 HTTP `402` /
  `invalid_request_error`，且原始请求与响应正文均已省略。因此当前只能证明
  客户端、Relay 与探针契约，不能宣称该账号已 verified Flash Vision；需先
  解决提供商侧账户/端点准入后再复测。
- 已加入 `scripts/probe_deepseek_flash_vision.mjs` 作为可重复的视觉准入
  探针。它只发送内置 1×1 合成 PNG，不启用 tools/stream，只输出状态、
  HTTP/错误码、结构校验、计数与内容摘要；上游响应读取上限为 1 MiB，
  原始请求、回复、凭据和本机路径均不进入报告。契约测试覆盖通过、402、
  结构异常、dry-run、不安全端点、不安全模型值和超限响应，当前为 `7/7`
  通过。只有真实探针退出 `0` 且状态为 `passed` 才能打开 Relay 的
  `DEEPSEEK_VISION_ENABLED`；其他结果继续 fail closed。
- 当前 Pure Debug APK SHA-256：
  `e8ceda41f50ab2766c3ec0767307ced81b3ce621b063563bb229a6d043db2620`。
- 当前 MobileCode AndroidTest APK SHA-256：
  `0b26a2bbb52d70e8cbb66cbd7251c8a5a7c9c947c806da8fa2912c4894c51a5f`。
- 当前 DevHarness Debug APK SHA-256：
  `6b6a9d544983ccdab83fa810d4496997e839657911cc6a4990a946e9b4b70534`；
  对应 AndroidTest APK SHA-256：
  `9f574a7f84a55ef27470c41ab82144a9990140f94b4e6b6ee494f2a50bc0e43c`。
- 当前 MobileCore Debug APK SHA-256：
  `fde869255fc95c753bab89d845737f25603ee27d8f5a9fa2dee36e2b132adea0`。
- 当前 MobileCore AndroidTest APK SHA-256：
  `a05f782da8d7381f2ad184b1cdcf560dade4a255796ca2e3310a42a174a6b0a6`。
- 上述六个当前 APK 均通过 v2 签名校验，证书 SHA-256 为
  `3055a47db8714fd318beb97b983045af4c608bf7fdb688a5e7e15457307b562a`。
- 专用 API 36 AVD 完成新版 APK 非计数 smoke：Android 属性明确分类为
  Emulator；MobileCore、MobileCode 与 MobileCode AndroidTest 三个 APK
  安装成功。清理该专用 AVD 的空白 App 状态后，飞行模式冷启动 20 秒保持
  进程存活，0 ANR、0 FATAL、crash buffer 为 0；关闭飞行模式后进程继续
  存活。恢复时窗口焦点不属于 MobileCode，因此未宣称前台恢复通过。AVD
  已关闭；该结果的 Gate 1 / Gate 2 credit 均为 none。
- 当前 `adb devices -l` 没有设备。Gate 1 的实体机 30 项、断网、SSE、
  重启、后台恢复、模型切换、RUNNING_LOW 和 900 秒温升，以及 Gate 2 的
  verified Omni 图片/音频仍是明确硬件阻塞，均不得标记通过。
