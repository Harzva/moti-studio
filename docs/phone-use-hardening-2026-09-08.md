# Phone Use 本地加固（2026-09-08）

本轮修改应用代码，不调整模型配置、版本号或发布渠道。既有 DeepSeek Vision 工作区改动保持原样。

## 一次性审批

- 审批卡增加 `Decline`；通过 coordinator 只撤销对应的有效票据，不清空其他待审批动作。
- 拒绝不会调用 provider 的 health、risk classification 或 execute；记录 `approval_declined` 脱敏证据，原始输入和凭据不进入证据。
- 同一票据的批准与拒绝，以 store 的同步移除为一次性决策点；已经消费或到期的票据不能再次执行。
- 控件自动禁用到期票据，并防止连续点击、旧票据回调和卸载后的回调。
- 只有 store 确认撤销成功才显示 `Request declined`。票据不可用时不暗示已经取消了执行中的动作。
- `Approval ticket consumed` 表示一次性决策已提交，不代表设备动作成功；动作结果仍由后续 trace 和 evidence 给出。

## 本 App 操作探针

- 不再选取第一个 editable 节点，也不回退到任意当前焦点输入框。
- 核验服务所属 App、唯一 Probe target、节点能力和敏感标记；将原生节点边界与当前 Flutter 控件位置交叉核对。
- Flutter logical 坐标经过设备像素比与明确坐标契约换算；缺失契约、非有限数值及越界坐标拒绝执行。
- focus、set text、坐标 tap 后重新观察，使用新的 generation / snapshot digest。每次 mutation 绑定相应的页面摘要。
- set text 和坐标 tap 后增加纯观察稳定检查：每轮等待 Flutter frame，观察间隔 120 ms，每个检查最多 3 次观察，预算为 700 ms；须连续两次目标、边界、映射坐标和摘要一致才执行下一步。
- 次数或预算耗尽不等于稳定，持续变化时明确阻断。预算不会强制取消已经进入原生层的观察请求，但超时返回后不继续派发 mutation。
- 原生 identity hash 包含 bounds，键盘造成的合法位置变化不能仅凭哈希改变判定为换了目标；必须重新核验目标与当前几何位置。
- 失败或界面失去当前操作上下文后停止后续 mutation。探针只操作 App 内固定测试字段，不计为真实模型实验或 benchmark。

## 本轮真机问题记录

- 首个加固构建通过受控原生 fixture 的 28 个步骤、10 项断言；该 fixture 不经过 Flutter 审批卡，不能替代应用内全链路验证。
- 应用内探针首次复测完成输入，但在后续坐标操作前停止（5/6），暴露了目标身份检查与实际页面更新之间的时序问题。
- 从重新安装启动、全程不使用 UIAutomator 的对照中，目标与几何校验通过，后续坐标操作仍被 `approval_preview_expired` 阻断。不得把这一失败记成通过，也不能通过关闭摘要绑定修复。
- Android 服务的事件合并窗口为 100 ms。后续修复以有界的纯观察稳定检查处理布局和事件延迟，不自动重试已经失败的 mutation。

原始调试截图和脱敏观测位于被 Git 忽略的本地 QA 输出目录，不作为公开 benchmark 产物。

安装途中手机剩余空间降至约 694 MB，覆盖安装返回 `INSTALL_FAILED_INSUFFICIENT_STORAGE`。只将本轮此前放入手机 Download 的旧 MobileCode APK 完整备份到电脑、校验 SHA-256 一致后移除手机副本；没有清理其他应用、账号数据或个人文件。

## 验证入口

```sh
cd mobile_agent
flutter test --no-pub \
  test/services/device_automation_provider_test.dart \
  test/widgets/phone_use_approval_actions_test.dart \
  test/widgets/phone_use_coordinate_mapper_test.dart \
  test/widgets/phone_use_mode_card_test.dart \
  test/widgets/phone_use_mode_card_safety_test.dart
flutter build apk --debug --flavor pure --no-pub
```

测试使用可控 fake provider 和本地票据，不需要真实账号或付费模型。

## 最终构建验证

- 13 个 Flutter 定向测试文件：167/167 通过（包括审批、坐标、稳定观察、生命周期、证据、路由及既有 Vision 回归）。
- 定向 Dart 分析：0 error；Home 大文件仍有 19 项既有 warning，本轮未通过无关清理隐藏这些问题。
- Pure Debug 构建成功；版本仍为 `0.1.78+68`，不是 Release 签名包。
- 最终 APK 为 123,219,942 字节，SHA-256：`fcfffd2382944005e05c9d16bd8a6b077f9bbeb7117736879027ba9759554f73`。
- Redmi Note 8 已覆盖安装成功，已安装 `base.apk` 与上述本地 APK 哈希一致。
- 该最终构建的受控原生 QA：10 项安全断言通过，记录 30 个步骤（含流程中的重新观察）；无截图 artifact、真实账号、真实商户、订单或支付。
- 应用内可见探针仍为 `warning`，7/8：输入成功，后续 3 次观察后仍找不到合格目标，因此在坐标 tap 前安全停止，没有继续 swipe。诊断为 `post_set`、`packageMatches=true`、`frameState=active`、`planFailure=none`、目标候选数为 0。这不是全链路通过。
- 一次性审批的新增拒绝流程已通过真实 ticket store + fake provider 的 widget 集成测试；没有把它算作真实模型触发审批的真机验收。

原生证据：`mobile_agent/qa-output/phone-use-hardening-redmi-20260908-02/action-evidence.json`（本地忽略，不发布）。

为排查可见输入框在原生交互节点中消失的问题，曾制作一个仅保持面板语义树生命周期的对照包。该包再次被手机存储不足拒绝安装，调试连接也未发现可用 VM 服务；该未获真机证实的实验随后撤回。保留的代码与手机构建为上述 167 项测试对应版本，不能把对照包的 168 项主机测试当作最终版本或真机通过。

## 仍未由本轮关闭的边界

- 本机 Flutter 探针输入后的目标节点可见性/更新问题，当前 7/8 的安全阻断仍需在空间充足后继续真机定位。
- 全 Agent run 的取消与异步风险分类发票之间的竞态，以及现有 shared store 在新 run 开始时的清理作用域。
- 真实模型 → 一次性审批 → 第三方 App 的端到端验收。
- 长期后台、低内存恢复、热稳定性与原生获批截图成功路径。
- Debug 构建和本地测试不替代 GitHub CI、Release 签名包或公开 benchmark 证据。

9 月 7 日的真机记录是旧构建的历史证据，不能直接算作这次新源码的真机验收。
