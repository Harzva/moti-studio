# DSH → CLI Hub 第一阶段

## 决策与范围

保留 MobileCode 现有 Alpine/PRoot、CLI Hub、ActionRunner 和 Agent 路由。
新增独立的 DSH Host 工具插件和手机前台能力桥，先覆盖唯一的只读能力：

`mobilecode_github_repo_list → github.repo_list → ActionRunner → github_cli_execute → Alpine gh`

这是一个能力提供端的实现，不是把 MobileCode 改名为 DSH，也不表示 APK 已内嵌
Node/Cordis/DSH Host 或已经能安装所有 DSH 插件。第一阶段的 Host 在隔离的桌面
测试环境运行；未来把 Host 放入 Alpine 需要单独实现持久进程、依赖兼容和私有挂载。

所有权：DSH 包只负责工具契约、连接和结果呈现；Flutter 负责逐次本地审批、连接生命周期
和数据出口；原有 CLI Hub/Alpine 继续负责受控命令执行。没有第二套模型路由或 Agent 主循环。

## 安全与接口

- 桥接默认关闭，入口位于工具页的“DSH CLI Hub（实验）”。退出页面或 App 进入后台即撤销连接。
- 仅绑定 `127.0.0.1` 随机端口；每次启动生成独立的 256-bit token，不复用 Helper 通用执行权限。
- 私有连接描述文件包含 `protocol/baseUrl/token`，目录权限 `0700`、文件权限 `0600`；不在界面、模型参数、公共日志中显示。
- 协议固定为 `mobilecode.clihub.v1`。请求仅允许 `protocol/requestId/limit`，数量为整数 `1..20`。
  `requestId` 的线协议语法为 8–64 个字母、数字、下划线或连字符；本包始终生成 UUID。
- 不接受 `approved`、`command`、`shell`、任意 taskKind、环境变量或凭据字段。
- 每次请求都必须在手机卡片上点“仅允许这一次”；60 秒未批准按拒绝处理。
- 批准明确包含向连接的 DSH／模型分享仓库元数据，结果可能包括私有仓库。
- 单个在途查询、请求 ID 防重放；请求体上限 2 KiB、读取总时限 5 秒；每连接最多记忆 128 个 ID，满后需要重新启用。
- 拒绝浏览器 Origin、非预期 Host、重定向式/代理式请求；无 CORS 或任意 shell 入口。
- 输出只保留校验后的仓库名称、GitHub HTTPS URL、私有标记、长度受限的描述及证据 ID。
  原始 stderr、异常、文件路径和凭据不通过桥发送。原有 ActionEvidence 仍保存在 App 内存中。
- 取消/停止撤销未批准的操作并丢弃晚到结果，但不声称能杀死已启动的原生命令。
  执行中的只读任务结束前仍占用并发锁；原生 GitHub 查询已有 90 秒超时。
- 未安装 Alpine/GitHub CLI 或未登录时返回受限失败类别，不自动安装、不自动登录、不复制桌面凭据。

端点（全部认证）：

| 方法 | 路径 | 用途 |
| --- | --- | --- |
| GET | `/v1/capabilities` | 声明唯一能力及本地逐次审批要求 |
| POST | `/v1/github/repos` | 提交只读查询，等待手机审批 |
| POST | `/v1/cancel` | 撤销指定请求；支持取消先于原请求到达 |

## 本次实现

- `mobile_agent/lib/services/dsh_cli_hub_bridge_service.dart`：手机桥、审批和严格出口。
- `mobile_agent/lib/widgets/dsh_cli_hub_bridge_card.dart`：开关、逐次审批和生命周期管理。
- `mobile_agent/lib/screens/home_screen.dart`：仅增加该卡片的导入和入口，保留已有改动。
- `packages/dsh-mobilecode-clihub`：独立 Host 插件；不修改现有 DSH 安装或活跃 profile。

现有 DSH Mobile Developer Suite 已核对。它提供项目识别、构建计划、受控构建和证据契约，
但其验收脚本不是本桥的生产入口。本次没有改动该 Suite，也不把 synthetic 验收结果
算成真实 Flutter/设备验收。

## 验证状态

- Flutter 最终定向回归：**97 项通过**，包括新桥 16 项、卡片 13 项及原有 CLI Hub/ActionRunner 测试。
  新桥测试中，Node 客户端实际请求 Dart HTTP 服务并进入 ActionRunner，批准/拒绝两条路径均通过；
  这两项的原生执行端是受控替身，不冒充真机 Alpine。
  卡片测试覆盖 360px／1.6 倍字体、后台停用、IndexedStack 隐藏和新路由覆盖时撤权，返回后不自动开启。
- 新服务、卡片及两组新测试的 `dart analyze`：通过。
- `flutter build apk --debug --flavor pure --no-pub`：构建成功。
- DSH 包：**23 项通过**（14 项 HTTP／安全、8 项真实 Cordis＋ToolRuntime、1 项真实 Loader＋Include）。
  覆盖 canonical value、独立 render、策略拒绝/放行、取消、卸载、重载、YAML 冷加载、
  仅禁用新增行时核心工具保留、序列化后新 Context 冷挂载。HTTP 数据均为测试样本。
- 独立临时 `DSH_HOME` 的 CLI `--dump-config`：通过；只组合了空 bundle profile 与唯一新增 loader 行。
  没有启动或修改正式 profile，也没有作 Web／Desktop 冷启动或真实模型调用。
- 包自身 preflight、DSH 技能的 extension preflight、`npm pack --dry-run`、新增文件敏感路径检查与 `git diff --check`：通过。
- 真机端到端：**未验证**。本轮 `adb devices` 未发现连接的设备，未安装本轮 APK、未读取真实仓库、未作模型真实调用。

版本基线：DSH／Tools／SystemPrompt `0.1.1-rc.2`，Cordis `4.0.1`，Schemastery `3.18.1`，
Loader `1.0.2`，Include `1.0.6`，本机 Node `24.16.0`。通过只读依赖解析使用已安装版本，未改其安装目录。

最终 APK：`mobile_agent/build/app/outputs/flutter-apk/app-pure-debug.apk`。
SHA-256：`bfe2724f68c49e12ff27e37c597fb90f7e51cafcb2bedc8da9fb679de1f83884`。
构建产物不提交到 Git。

构建沿用了既有依赖，工具仍提示部分插件的 Kotlin Gradle Plugin 及 iOS Swift Package Manager
未来兼容性警告；本次没有借机升级依赖。

## 真机验收与撤回

接回已授权 Android 设备后，安装本轮 debug APK，手动启用桥接；先确认现有 CLI Hub 的
Alpine 和 GitHub CLI 已就绪。桌面隔离 Host 通过同端口 ADB 转发访问 loopback，
连接描述文件仅在私有临时目录传递，不打印 token，不提交到仓库。

验收顺序：拒绝一次确认无执行 → 批准一次受限查询 → 检查结构化结果与证据 →
取消/后台/停止确认撤权 → 卸载插件确认工具消失。若缺少登录，停在“需要登录”，由用户走原有登录入口。
这组步骤未执行前，不宣称 DSH → 真机 Alpine 已闭环。

撤回不影响已有 Agent 或 Alpine：在手机停止桥接；在隔离 DSH composition 停用本插件的 loader 行。
本次不提交、不推送、不发布包、不修改运行中的 DSH profile。
