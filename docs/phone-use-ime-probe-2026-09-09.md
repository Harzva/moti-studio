# Phone Use 输入法相关真机复测（2026-09-09）

## 已确认的证据

- 手机空间已充足。用户重新开启的是 `使用MobileCode` 服务；`MobileCode快捷方式` 单独开启不代表服务启用。
- 打开 MobileCode 前台后，服务状态为 `ready`，已启用、已连接，`backgroundRestricted=false`。
- 语义树常驻对照包构建和安装成功，13 个定向测试文件的 168 项测试通过。对照 APK 的 SHA-256 为 `f13fae35550937259e975f2aa0bd5a556e39570fddaa46c03681fa009fb43a81`，与手机已安装包一致。
- 该对照未修复应用内探针：完成观察、聚焦、再次观察后，`setTextRef` 因 `approval_preview_expired` 被阻断，结果为 `warning`、3/4，未写入文本。错误详情是 frame 已过期、摘要不匹配、原因为 accessibility event。
- 本轮实际探针运行期间没有使用 UIAutomator，没有调用真实模型，没有操作第三方 App 的业务界面，也没有真实交易。

原生只读观察与画面形成以下对照。关闭键盘后还滚动了摘要页面，因此节点总数不同，不能把总数变化都归因于键盘。

| 观察时机 | 节点总数 | 可见节点 | Editable 节点 | Interactive 节点 |
| --- | ---: | ---: | ---: | ---: |
| 探针前，键盘隐藏 | 26 | 26 | 1 | 15 |
| 探针已结束，键盘展开 | 23 | 0 | 1 | 0 |
| 键盘关闭并滚动至摘要 | 30 | 30 | 1 | 21 |

三次观察均对应本 App 的根窗口与活动 frame。键盘展开时画面中仍看得到测试字段，但 Android 将该根下的全部节点标为不可见。现有证据支持“输入法展开期间的可见性变化”，不能单独断言是 MIUI 遮挡计算、缓存传播或某个内部实现错误。

## 排除和安全边界

- `SemanticsHandle` 不能覆盖 Android 原生节点的 `isVisibleToUser`；该对照没有证明其有效，后续修正撤回它。
- Native 按 `node.isEditable` 合成 `set_text` action。本次节点先被可见性条件排除，所以不能把故障归为“Flutter 少发了 set_text action”。
- 不放宽包身份、可见性、唯一目标、几何、摘要和一次性审批校验；失败后不自动重试 mutation。
- 固定自测字段可使用 `TextInputType.none` 隔离软件键盘，而继续保持可编辑、可聚焦并通过无障碍接口写入。此调整只改变本 App 受控测试字段，不改变聊天框或凭据字段，也不代表第三方 App / 输入法兼容问题已解决。

## 后续验收

固定自测字段的无软件键盘版本仍需重新构建、安装并完成真机验证；通过前不记为 UI 全流程修复。

本地脱敏观察和截图保存在被 Git 忽略的 `mobile_agent/qa-output/phone-use-resume-redmi-20260909-01/`，不作为公开 benchmark 产物。
