# MobileCode 本地、发布与 Phone Use 验收审计

审计日期：2026-09-07。本文是当日实测与代码证据快照；旧验收记录与本次执行结果分开列示。

## 结论

MobileCode 当前源码版本为 `0.1.78+68`，已有 Flutter 客户端、模型路由、MobileCore v2 本地推理控制面、Android Phone Use 无障碍执行、审批和 ActionEvidence。实现范围较完整，但不能据此宣称 Phone Use 已完成真实模型、真实手机、多应用端到端验收。

当前工作区存在未提交的 DeepSeek Flash Vision / DeepSeek Auto / Relay / 集成测试修改；本地也有尚未推送的交接文档提交。因此本地、远端开发分支和正式发布产物不能视为完全一致。

**当晚真机更新：** Redmi Note 8 已安装并启动当前 Pure Debug 包，安装后 APK 哈希与本地构建一致。用户开启 MobileCode 无障碍后，原生假餐厅流程连续 **3/3 通过**（每轮 28 步、10 项断言）；Flutter Tools 面板的 dry probe 通过，action probe **6/6 接受且测试文本写入成功**。这证明原生安全 fixture 与可见面板动作链，不代表真实模型、一次性审批卡、多 App 或长期后台验收完成。下方安装排障过程作为历史记录保留，以本结论和文末最新真机结果为准。

## 本地与远端

- 本地分支：`codex/mobilecore-attachment-reactivation`。
- 本地 HEAD：`b841171`。
- 远端同名分支：`422c251`。
- 本地领先同名远端 1 个提交（交接文档），另有 10 个 tracked 文件修改及 9 个 untracked 条目；目录条目可能包含多个文件。这是本轮新增审计文件之前的状态。
- 未提交内容包括 Vision service、picker gate、一次性审批 UI、Home 路由、managed Relay 及 capability gate、探针、Flutter 集成测试和 AndroidX runner 约束。
- 发布与合并结论须同时核对 GitHub PR、默认分支与 Release；不能只比较 `version: 0.1.78+68`。
- 旧交接首页仍使用 8 月 7 日快照，应结合其 8 月 22/23 日 Vision 检查点和当前 Git 状态阅读。

本次远端实时核对（fetch 与 GitHub API）：

| 对象 | 结果 |
| --- | --- |
| 当前工作分支 upstream | `422c251`，本地 `ahead 1 / behind 0` |
| 本地与远端 `main-dev` | 同为 `5ac3090`，`ahead 0 / behind 0` |
| GitHub 默认分支 `main` | `6b76411`；开发线 `main-dev` 比它多 124 个提交 |
| 当前 HEAD 相对 `main-dev` | 多 2 个提交：PR46 实现 + 本地 handoff |
| [PR #46](https://github.com/Harzva/mobilecode/pull/46) | `Close MobileCore adaptive routing gaps`，Open / clean，base 为 `main-dev`，尚未合并 |
| PR46 CI | Mobile Runtime CI、Android App Smoke 均成功；只覆盖远端 `422c251`，不覆盖当前本地候选 |
| 最新开发发布 [v0.1.78](https://github.com/Harzva/mobilecode/releases/tag/v0.1.78) | 2026-08-07 pre-release，commit `4275c76`；早于 PR46 和未提交 Vision 修改 |
| Release 资产 | `mobilecode-v0.1.78.apk`，33,073,027 bytes；该 Release 无 iOS archive/simulator 资产 |

因此，“本地 `main-dev` 已同步”成立，“当前开发工作区已同步”不成立。GitHub 默认分支、PR 开发线和预发布包目前也是不同代码快照。

## 本次实测

| 检查 | 2026-09-07 结果 | 能证明的范围 |
| --- | --- | --- |
| Flutter 定向回归 | 131/131 通过 | Phone Use service/provider/widget、证据、模型路由、本地策略、Vision service/审批等；非真机证明 |
| Relay 与 Vision 探针 Node 契约测试 | 14/14 通过 | 本地受控协议与拒绝路径，不代表真实模型端点可用 |
| 假外卖验收 runner 主机测试 | 4/4 通过 | 主机脚本逻辑，不代表已经运行手机场景 |
| MobileCore 双 App runner 主机测试 | 16/16 通过 | 主机验收工具，不代表实体机 30 项已执行 |
| 定向 Dart analyze | 无 error/warning；2 个 info | 七个相关 service/widget 文件，非全仓静态分析 |
| 当前 Pure Debug APK 构建 | 通过，Gradle 64.8 秒 | 当前工作区可生成安卓调试包 |
| APK 元信息与签名 | `0.1.78+68`，minSdk 24，targetSdk 36，v2 签名通过 | 当前本地调试产物，不是正式 Release 签名验收 |
| Redmi Note 8 安装与授权 | Android 11 / API 30，Pure Debug `0.1.78+68` 已安装启动；无障碍 connected / ready | 已核实安装 APK 哈希与本地构建一致，不是 Release 包验收 |
| 原生假餐厅 fixture | 连续 3/3 通过；每轮 28 步、10 项断言 | 真实 Accessibility 动作与交易/截图保护；不是模型或 Flutter 审批 UI E2E |
| Flutter Tools Phone Use 面板 | Dry probe passed；Action probe passed，6/6 accepted，Set text true | 可见按钮 → Dart coordinator → 原生动作 → 面板反馈；坐标派发接受不等于已独立验证命中 |

当前调试包：`mobile_agent/build/app/outputs/flutter-apk/app-pure-debug.apk`。

SHA-256：`48f50feb9e3d5c980d05d614baf8eab20314dcfc7584e8aad85cf7390ac7c688`。

初次连接排障时，ADB 只识别另一个 Android Emulator，本轮未操作该模拟器。当时默认 LIBUSB 与独立临时 legacy USB backend 均未找到 Redmi 的 ADB transport，USB 枚举只有 MTP interface，并非 `unauthorized` 状态。临时 ADB server 检查后已关闭；此问题后来已由用户调整手机配置解决。

开发者模式、USB 调试传输、USB 安装授权及 App 无障碍权限是不同的前置条件。后续已逐步完成连接、手机侧正常安装和由用户手动启用 MobileCode 无障碍；未通过 ADB 修改 secure settings 或绕过小米账号验证。

## Phone Use 的实现与证据边界

核心链路：

`Flutter Phone Use UI → DeviceAutomationCoordinator / 审批 / ActionEvidence → MethodChannel → Android AccessibilityService → 当前窗口与动作 → 再观察和结果验证`

- `mobile_agent/lib/widgets/phone_use_mode_card.dart`：状态、语义观察和交互 UI。
- `mobile_agent/lib/services/device_automation_provider.dart`：动作协调、凭据槽、审批票据和证据。
- `mobile_agent/lib/services/phone_use_accessibility_service.dart`：Flutter 原生桥。
- `mobile_agent/android/app/src/main/kotlin/com/mobilecode/app/MainActivity.kt`：MethodChannel 分发。
- `mobile_agent/android/app/src/main/kotlin/com/mobilecode/app/PhoneUseAccessibilityService.kt`：语义树、ref 生命周期、坐标、手势、文本、风险判断、截图和恢复状态。

原生截图通路要求 Android API 30+，手势要求 API 24+。Redmi 实测为 API 30，服务报告截图 capability 可用；本轮验证了敏感截图被阻止，但没有运行获批的原生截图成功路径。另保存的 App 测试面板截图来自主机诊断，不应冒充原生截图通路验收。

| 验收方式 | 真实经过的路径 | 未覆盖部分 |
| --- | --- | --- |
| Flutter unit/widget tests | Mock MethodChannel / fake provider / 审批与证据逻辑 | 实际系统授权、OEM 后台管理和真实手势 |
| `harvis_mobilecode_phone_use_real_device_smoke.py` | ADB 安装/启动、`input tap/text`、截图和 UI 断言 | App 的 AccessibilityService、Flutter 审批、模型决策 |
| `run_phone_use_takeout_qa.py` | Debug bridge → 真实 AccessibilityService → App 内假餐厅 fixture | Flutter UI 审批卡、Agent tool → Dart coordinator、真实模型和第三方 App |
| 目标完整验收 | 真实模型观察/决策 → App 内审批 → 原生动作 → 再观察 → 证据 → 明确结束 | 当前 Redmi 尚无此结果 |

假外卖 runner 不安装 APK、不自动开启无障碍权限。它要求 Debug 包已安装且服务 `ready`，验证输入、点击、过期 ref 拒绝、坐标契约、交易风险、旧审批拒绝、无审批提交阻止及 `commitAttempts == 0`。fixture 不连接真实商户或支付；runner 的受控 `approved=true` 不能替代 Flutter 审批 UI 端到端验收。

## 仍需闭环的升级项（按优先级）

1. **P0：Redmi Phone Use 完整链。** 安装、无障碍、原生 fixture 和 Tools 动作 probe 已通过。下一步补真实一次性审批卡的允许/拒绝/过期/取消及证据，再以真实模型和受控第三方 App 验证多步骤决策、再观察、失败恢复与停止。当前没有独立的 Phone Use Flutter integration test；不能用 probe 的直接 `approvalGranted: true` 替代真实审批链。
2. **P0：MobileCore 双 App 实体机。** 30 项 buffered/SSE、离线、模型切换、重启、低内存、后台限制恢复和不少于 900 秒的真实温升验收。历史模拟器 30/30 结果不能替代。
3. **P1：本地多模态。** verified Qwen2.5-Omni main/mmproj、真实 image/audio 能力、离线推理、取消、内存和恢复；不能把泛用 GGUF 图片成功算作 Omni 音频验收。
4. **P1：云端 Vision 真实准入与完整 App 链。** 旧 8 月 22/23 检查点记载真实探针 HTTP 402；本轮未复测真实提供商。Fake Relay 和契约测试通过不代表账号/端点开通，应先用合成素材完成官方端点准入，再验证一次性云上传审批与结构化返回。
5. **P1：可计数的 Phone Use benchmark。** 现有 readiness 为 `passed_with_open_requirements`：30 个任务各 3 次真实 agent callback、T2 实体机证据、至少一个官方 benchmark adapter 和 counted baseline 尚需补齐。
6. **P1：iPhone 交付验收。** 历史 iOS Simulator 和 unsigned archive 不替代签名 iPhone 实测。Android Accessibility 结果也不能转记为 iPhone 跨 App 自动化能力。
7. **P2：源码—CI—发布收口。** 审查未提交 Vision 改动，更新当前 handoff，按实测结果决定合并与发版；在此之前保留本地候选、远端开发分支和 Release 的区别。
8. **P2：Android 构建兼容升级。** 本次构建提示 `device_info_plus`、`file_picker`、`flutter_foreground_task`、`share_plus`、`speech_to_text` 仍应用 Kotlin Gradle Plugin。核查这些插件的兼容版本并按 Flutter/AGP 官方迁移要求协调升级。当前构建成功，此告警属于后续兼容性工作，不能视为当前构建失败。

## 已有历史证据

- `docs/mobilecore-mobilecode-next-thread-handoff.md`：8 月 7 日主快照及 8 月 22/23 日 Vision 附加记录；历史 Flutter 全量 594/594、Fake Relay App 集成 3/3，均不代表本次全量重跑。
- `docs/mobilecore-dual-app-qa.md`：真实本地 GGUF、模拟器 15 buffered + 15 SSE、切换和离线证据；实体机温升/恢复仍开放。
- `docs/mobile-harness-benchmark/reports/phone-use-v1-readiness.md`：30 任务合同与未完成的计数门禁。
- `docs/releases/v0.1.78.md`：发布包、Android 模拟器、iOS simulator/unsigned archive 的历史记录与 remaining gates。

## 架构展示

已有 README 和 `docs/mobilecode-container-architecture.md` 中的 Mermaid 架构图；`docs/mobilecode-principle-video.html` 属于早期说明视频页面，其 APK 链接仍指向 v0.1.24，不能作为当前能力与验收状态总览。

本轮新增独立 HTML：`docs/mobilecode-architecture-audit-2026-09-07.html`，用实际源码解释客户端、编排、推理、原生执行与证据边界，并明确 Phone Use 实现和真机验收之间的区别。

页面已在浏览器实际打开并验证模块点击详情；360px、当前 681px 和 1280px 下均无整页横向溢出。内嵌 JavaScript 语法检查通过，源码相对链接已核对。模型推理、开发工具、设备动作分别展示，避免误画成 MobileCore 直接调用 Android 或 Android 直接调用 iOS。

## 可复核命令

在 `mobile_agent` 中：

```sh
flutter test --no-pub --reporter expanded test/services/phone_use_accessibility_service_test.dart test/services/device_automation_provider_test.dart test/widgets/phone_use_mode_card_test.dart test/core/evidence/action_runner_test.dart test/core/evidence/action_evidence_model_test.dart test/services/mobilecore_adaptive_policy_test.dart test/services/deepseek_flash_vision_service_test.dart test/widgets/deepseek_vision_approval_dialog_test.dart test/services/model_routing_service_test.dart test/services/model_provider_preset_service_test.dart
dart analyze lib/services/phone_use_accessibility_service.dart lib/services/device_automation_provider.dart lib/widgets/phone_use_mode_card.dart lib/services/deepseek_flash_vision_service.dart lib/services/deepseek_vision_picker_gate.dart lib/services/model_routing_service.dart lib/services/model_provider_preset_service.dart
flutter build apk --debug --flavor pure --no-pub
```

在仓库根目录中：

```sh
node --test relay/mobilecode-token-relay-worker.test.mjs scripts/test_probe_deepseek_flash_vision.mjs
python3 scripts/test_run_phone_use_takeout_qa.py
python3 scripts/test_run_mobilecore_dual_app_qa.py
```

## 参考

- [Android 官方真机连接与 USB 排障](https://developer.android.com/studio/run/device.html)
- [Flutter Built-in Kotlin 迁移说明](https://docs.flutter.dev/release/breaking-changes/migrate-to-built-in-kotlin/for-app-developers)

本轮新增审计说明和架构展示，执行本地测试、构建、真机安装与安全调试；未修改应用功能，未提交、推送、合并或发布。

## 后续真机进展：2026-09-07 20:37（北京时间）

以下小节保留当晚安装排障过程，阻塞状态已被文末安装成功和真机测试结果取代。

用户开启 USB 调试后，Redmi Note 8 的 ADB interface 已出现，实体机 transport 状态为 `device`。此前的 USB/ADB 连接阻塞已解除，上文未连接状态仅保留为初次审计记录。

- 系统：Android 11 / API 30，MIUI 12.5；支持 ARM64。
- 内存：总计约 3.55 GiB；读取时可用约 1.40 GiB。
- 存储：`/data` 剩余约 1.2 GB，使用率 98%。
- 设备上未查询到已安装的 `com.mobilecode.app`。
- 已尝试安装本次构建的 Pure Debug APK，两次均返回 `INSTALL_FAILED_USER_RESTRICTED: Install canceled by user`。
- 当前阻塞转为 MIUI 的 USB 安装限制或安装确认。已请用户检查「USB 安装」并允许 MobileCode 安装；尚未改变该系统授权。
- App 尚未成功安装，无障碍服务、原生假页面、Flutter 审批和真实模型闭环均未开始执行。连接成功不能计为 Phone Use 测试成功。

下一步：确认手机侧安装授权 → 安装 Debug APK → 首次启动 → 由用户开启 MobileCode 无障碍服务 → 安全假页面原生验证 → Flutter 可见审批路径验证。当前先验证 Phone Use，不下载大模型。

### 手动安装准备

用户反馈 MIUI 开启「USB 安装」要求 SIM 卡。ADB 已在无 SIM 状态下连通；SIM 要求不属于 ADB 连接本身。小米公开资料中未找到此版本 SIM 校验目的的明确说明。

已将本次调试 APK 复制到手机「下载」目录，文件名为 `MobileCode-debug-0.1.78-20260907.apk`（123,182,501 bytes）。手机端 SHA-256 与本地构建产物一致。后续可由用户通过文件管理器启动正常安装流程；若系统要求安装来源授权，由用户处理。此路径仍待实际安装验证，不能提前宣称绕过了限制或 App 安装成功。

### 继续操作：系统安装与点击权限边界

用户授权继续后，已复核 ADB 连接正常、APK 仍在下载目录，但 `pm path com.mobilecode.app` 尚无安装路径。通过系统 Intent 已成功打开「文件」应用的 Download 目录；直接打开 APK 未进入安装界面。

尝试点击该文件界面的搜索按钮时，系统明确返回 `SecurityException: Injecting to another application requires INJECT_EVENTS permission`。当前 MIUI「USB 调试（安全设置）」未启用，电脑无法代替用户点击文件与安装确认；未修改该开关，也未通过 ADB 写入系统权限或绕过安装限制。

当前必要人工步骤：在已打开的 Download 页面搜索 `MobileCode`，点开 `MobileCode-debug-0.1.78-20260907.apk` 并按系统提示安装。安装成功后，再由用户在系统设置中明确启用 MobileCode 无障碍服务。

安全测试入口已经复核：首次运行 `scripts/run_phone_use_takeout_qa.py` 不加 `--approve-artifacts`，仅操作本 App 的 Debug 假餐厅 fixture，不打开第三方 App，不录屏或默认截图，并验证未审批交易提交被阻断、`commitAttempts == 0`。这些测试仍未在此 Redmi 上执行，不能把前置准备或 ADB 导航算作 Phone Use 通过。

### 再次配置后的核验

用户再次配置后，ADB 模拟点击与文本输入已实际生效：可以打开文件搜索并输入 `MobileCode`。此前的 `INJECT_EVENTS` 阻塞已解除。但再次执行 USB 安装仍返回 `INSTALL_FAILED_USER_RESTRICTED`，设备尚无 `com.mobilecode.app`。已启用的无障碍服务为系统「无障碍菜单」，不是 MobileCode。

系统「文件」应用能搜索到 APK，但点击后未进入安装界面；已转到小米「文件管理」的首次使用确认页，涉及文件访问、联网说明和隐私协议，等待用户自行确认。未代为同意该新增授权，未开启 MobileCode 无障碍服务，真机动作测试仍未执行。此时 `/data` 可用空间约 1.1 GB。

### 应用内审批路径的新增核查

只读代码核查进一步确认：`MobileUseScreen` 不是当前可达主入口，其兼容扩展中的会话方法为空实现；实际入口为 Home Tools 中的 `PhoneUseModeCard`。该卡的动作 probe 直接向 coordinator 传入 `approvalGranted: true`，不能计为真实审批卡闭环。

真实一次性审批卡位于 Home 的 agent trace，依赖模型/provider 路径触发；当前没有离线 fixture 注入该 UI 的入口，也没有 Phone Use 的 Flutter integration test。审批卡只有「Allow once」，没有显式拒绝/取消按钮；不处理时依靠 20 秒票据过期，Agent run 的取消不等同于取消待处理票据。后续应单独验证并补齐这些产品路径，不能用原生假餐厅 runner 或 mock/widget tests 替代。

用户确认已同意文件管理器协议后，已从其「最近」页面打开调试 APK，进入小米安装器，观察到「安装包扫描中，请稍候」。随后前台转为小米账号申诉页面；未操作账号、提交申诉或读取凭据，已暂停等待用户本人处理或退出。尚不能确认这次切换由安装器触发还是手机侧并行操作；不能据此认定安装必需账号申诉。最终包查询仍未发现 MobileCode，安装和 Phone Use 测试均未完成。

用户再次要求继续后，重新从文件管理器打开 APK，经过安装器的 ICP 信息提示和未经过小米安全审核确认。已核实安装器目标为 MobileCode 0.1.78、来源为文件管理，未点击同页广告应用。点击「继续安装」后实际进入「小米账号安全验证」，要求验证账号绑定的安全手机号。此时安装器到账号验证的跳转已被本轮操作直接观察到；当前阻塞为手机侧身份验证，不是 ADB 连接或应用运行错误。未点击发送验证码、未处理短信/凭据、未提交账号重置；等待用户在手机上自行完成。MobileCode 仍未安装，不能宣称 Phone Use 真机通过。

## 最新真机结果：安装完成，原生与面板测试通过

用户完成账号验证并安装、手动开启 MobileCode 无障碍后，已确认：

- `0.1.78+68`、`DEBUGGABLE`、`run-as` 可用、Debug bridge 返回成功；安装后的 base APK 哈希与本文本地构建 SHA-256 完全一致。
- 服务 `accessibilityEnabled=true`、`serviceConnected=true`、`lifecycleState=ready`；录音不是本次测试前置条件，保持拒绝，未录音。
- 3 轮原生假餐厅测试均 `passed`，每轮 28 个步骤、10 项断言。过期 ref 拒绝、坐标契约、可信交易风险和 preview digest、旧审批拒绝、未审批提交阻断、`commitAttempts == 0`、敏感截图阻断均通过。这里是 10 项断言重复执行 3 次，不是 30 个独立 benchmark 任务。
- 实际可见入口为 `Home 抽屉 → 构建与发布 → Tools → 向下滚动 → Mobile Phone Use`。能力中心的“安全权限”是另一条状态入口，不能据此推断 Tools 卡片不可达。
- Flutter 面板 `Dry probe status: passed`；动作复测为 `Action probe status: passed`、`Actions accepted: 6/6`、`Set text: true`、`Blocked reason: none`。截图可见固定假文本确实进入 Probe target。
- 初次启用后短暂出现 `background_restricted`，切回 App 恢复 `ready`；后续设置/桌面/返回短探针均为 `ready`，原生 `global_home` 被接受。没有改变电池或后台系统开关，也没有将短探针算成长期后台、断连重启或 15 分钟稳定性验收。

### 调试工具干扰与复测方法

首轮面板动作在执行期间同时运行 `uiautomator dump`，结果为 2/6，后续动作报 `accessibility_service_not_connected`。独立检查发现，仅运行一次 dump 就会改变该服务的连接时间戳；[Android UiAutomation 官方文档](https://developer.android.com/reference/android/app/UiAutomation#FLAG_DONT_SUPPRESS_ACCESSIBILITY_SERVICES) 说明其默认会抑制其他无障碍服务。

因此首次受干扰结果不作为产品回归。复测先通过可见按钮启动动作，等待动作完成，再用不连接 UiAutomation 的主机截图检查；此时得到 6/6 接受与文本写入成功。3 轮原生 fixture runner 都没有调用 `uiautomator dump`，不受这次观察方法影响。

原生 fixture 3 轮没有截图；另保存的诊断截图只包含本 App 测试面板、固定假文本和系统状态栏，均留在本地 ignored QA 目录，不是发布资产，也没有调用原生截图成功路径。

### 本地可复核证据

- [原生 fixture 第 1 轮](../mobile_agent/qa-output/phone-use-takeout-redmi-20260907-01/action-evidence.json)、[第 2 轮](../mobile_agent/qa-output/phone-use-takeout-redmi-20260907-02/action-evidence.json)、[第 3 轮](../mobile_agent/qa-output/phone-use-takeout-redmi-20260907-03/action-evidence.json)。
- [前后台短探针](../mobile_agent/qa-output/phone-use-takeout-redmi-20260907-01/lifecycle-probe.json)：包含观察范围限制，未独立断言每次导航后的前台 Activity。
- [面板复测与工具干扰证据](../mobile_agent/qa-output/phone-use-takeout-redmi-20260907-01/ui-probe-evidence.json)、[面板通过截图](../mobile_agent/qa-output/phone-use-takeout-redmi-20260907-01/phone-use-panel-clean-summary.png)、[测试文本写入截图](../mobile_agent/qa-output/phone-use-takeout-redmi-20260907-01/phone-use-panel-clean-action.png)。截图已由主代理及 cxluna 复核，仍按 local-only 材料处理。

复核命令（替换实体机序列号，不复用已有输出目录）：

```sh
python3 scripts/run_phone_use_takeout_qa.py --serial <physical-device-serial> --output mobile_agent/qa-output/<new-run-directory>
```

### 不能由本轮推导的结论

面板动作 probe 直接给 coordinator 提供受控 `approvalGranted: true`；没有实际走一次性审批卡、真实模型决策和第三方 App。6/6 accepted 表示动作被接受、测试文本成功写入，但没有分别验证每次坐标 tap/swipe 的实际命中。静态核查提示该 probe 将 Flutter logical 坐标直接交给原生，且选择第一个 editable 节点；应补坐标空间换算/命中断言与目标身份约束。这是后续检查项，不应冒充本次已复现失败。

此外，原生执行入口检查 enabled/connected，但不强制检查 lifecycle；`background_restricted` 时是否应阻断动作仍需明确产品契约并独立实测。真实审批 UI 的拒绝/取消、长时间后台与低内存恢复、真实模型和跨 App 任务、原生获批截图成功路径仍开放。
