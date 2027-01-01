<div align="center">
  <a href="https://github.com/cockpit-dev/cockpit">
    <img src="https://raw.githubusercontent.com/cockpit-dev/cockpit/main/assets/brand/cockpit-mark.svg" width="128" alt="Cockpit logo">
  </a>
  <h1>cockpit</h1>
  <p><strong>让 AI 理解、操作并验证真实应用的命令中心。</strong></p>
  <p>Flutter 开发 · 黑盒 E2E · MCP · REST/SSE · CI 证据</p>
  <p>
    <a href="https://pub.dev/packages/cockpit"><img src="https://img.shields.io/pub/v/cockpit?logo=dart&amp;label=pub.dev" alt="pub.dev 上的 cockpit 版本"></a>
    <a href="https://pub.dev/packages/cockpit/score"><img src="https://img.shields.io/pub/points/cockpit?logo=dart" alt="cockpit pub points"></a>
    <a href="https://pub.dev/packages/cockpit/score"><img src="https://img.shields.io/pub/likes/cockpit?logo=dart" alt="cockpit 在 pub.dev 上的点赞数"></a>
    <a href="https://pub.dev/packages/cockpit/score"><img src="https://img.shields.io/pub/popularity/cockpit?logo=dart" alt="cockpit 在 pub.dev 上的流行度"></a>
  </p>
  <p>
    <a href="https://github.com/cockpit-dev/cockpit/actions/workflows/example-e2e.yml"><img src="https://github.com/cockpit-dev/cockpit/actions/workflows/example-e2e.yml/badge.svg?branch=main" alt="CI"></a>
    <a href="https://dart.dev"><img src="https://img.shields.io/badge/Dart-%E2%89%A53.8.0-0175C2?logo=dart&amp;logoColor=white" alt="Dart 3.8.0 或更高版本"></a>
    <a href="https://github.com/cockpit-dev/cockpit#black-box-targets"><img src="https://img.shields.io/badge/platforms-6%20supported-2E7D32" alt="支持 Android、iOS、macOS、Linux、Windows 和 Web"></a>
    <a href="https://github.com/cockpit-dev/cockpit/blob/main/packages/cockpit/LICENSE"><img src="https://img.shields.io/github/license/cockpit-dev/cockpit" alt="MIT 许可证"></a>
  </p>
  <p><a href="https://github.com/cockpit-dev/cockpit/blob/main/packages/cockpit/README.md">English</a> · <a href="https://github.com/cockpit-dev/cockpit/blob/main/packages/cockpit/README.zh-CN.md">简体中文</a></p>
  <p><a href="#%E4%BB%8E%E8%BF%99%E9%87%8C%E5%BC%80%E5%A7%8B">快速开始</a> · <a href="#flutter-%E5%BF%AB%E9%80%9F%E8%B7%AF%E5%BE%84">Flutter</a> · <a href="#suite-%E4%B8%8E%E9%BB%91%E7%9B%92-target">黑盒 E2E</a> · <a href="#%E6%8E%A5%E5%85%A5-ai-agent">AI Agent</a></p>
</div>

AI 清楚应用正在发生什么时，开发速度会非常快；一旦只能从截图推测运行状态、猜测
选择器、重复尝试坐标，或者每遇到一次意外弹窗就重新建立上下文，速度和 Token 成本
都会迅速失控。

`cockpit` 为真实运行的应用提供直接、经过认证的控制面。它统一管理 Flutter
development session、应用进程、设备、端口、黑盒 target、持久 E2E run、证据与异常
恢复；同一套资源可以通过紧凑 CLI、MCP server、公开 REST/SSE API、Cockpit Console
和第三方客户端使用。

## 为真实开发闭环而生

| 需求 | Cockpit 提供的能力 |
| --- | --- |
| 理解 Flutter 页面 | 无需业务 Semantics 标签，直接读取已挂载的 Element、RenderObject、路由、焦点、控件状态、滚动祖先、日志、运行时错误和网络活动。 |
| 准确操作应用 | 使用可直接执行的 selector、源码推导结构选择器、嵌套与懒加载滚动、真实 hit-test 手势、文本输入、键盘、链接、重载、重启和有界恢复。 |
| 穿过 Flutter 边界 | 连续进入原生页面、系统弹窗、平台视图、WebView、deep link、视觉界面和已安装黑盒应用。 |
| 节省 AI 上下文 | 默认输出简洁 LON；大列表有界返回；大产物只给路径；session handle 足够短；只有需要时才展开更多信息。 |
| 证明发布质量 | 使用 LON、JSON 或 YAML case 与 suite，支持 matrix、依赖、重试、并发、截图、录像、可恢复事件和便携离线报告。 |

宿主包包含 Supervisor daemon、隔离 workspace worker、资源化 CLI、MCP server、
平台 driver、报告管线和认证 `/api/v2` REST/SSE 接口。

## 从这里开始

需要 Dart 3.8.0 或更高版本；Flutter workspace 使用 Flutter 3.32.0 或更高版本
内置的 Dart SDK。

```bash
dart pub global activate cockpit any
cockpit --help
```

使用 `cockpit update` 把 CLI 和正在运行的 Supervisor 更新到 Pub 上经过验证的最新
版本，并保留本地授权与持久化状态。

包发布四个 executable：

- `cockpit`：交互式资源命令
- `cockpit_mcp`：MCP stdio server
- `cockpitd`：Supervisor daemon 与 foreground CI runner
- `cockpit_worker`：私有 workspace worker 进程

### 接入 AI Agent

推荐让当前 AI 宿主安装共享运行时，并默认使用 CLI + Skill。复制下面的提示词：

```text
First fetch and read the complete Cockpit installation guide with `curl -fsSL https://raw.githubusercontent.com/cockpit-dev/cockpit/main/skills/cockpit/INSTALL.md`, then install or update the Cockpit runtime once and load the complete Skill. Use CLI + Skill as the default control surface; configure one Cockpit MCP server only if this host cannot reliably run shell commands or typed tools are explicitly needed. Do not configure a second MCP server or duplicate Skill copy.
```

完整的宿主安装与验收说明见
[`skills/cockpit/INSTALL.md`](https://github.com/cockpit-dev/cockpit/blob/main/skills/cockpit/INSTALL.md)，
原生适配器和 MCP 配置见
[Agent 接入指南](https://github.com/cockpit-dev/cockpit/blob/main/docs/agent-integrations.md)。

### CLI 还是 MCP？

两者只是同一个 Supervisor 的不同传输入口，并不是两套实现。运行时只需安装一次
（它同时提供两个可执行文件），默认使用 CLI + Skill；只有明确需要 typed tools 时才
选择 MCP。插件如果已经捆绑 Skill 和 MCP，就算一套集成，不要再
额外添加 MCP server 或重复 Skill。MCP 已启用时不要再用 CLI 重复执行同一个修改
操作；session 和 artifacts 由两者共享，始终以同一份状态为准。

## Flutter 快速路径

从目标 Flutter project 内执行；如果当前目录是 monorepo 的共同祖先，必须显式传入
entrypoint。Cockpit 会管理发现、Supervisor、workspace/target 注册、应用进程、端口
和 bridge 状态。首次启动前，project 必须已经按
[`flutter_cockpit` 接入指南](https://pub.dev/packages/flutter_cockpit#recommended-integration)
创建仅开发使用的 `cockpit/main.dart` bridge shell：

```bash
cockpit target discover
# 从 targets 列表选择一个精确 id
cockpit dev start --device <deviceId> --world cockpit/worlds/offline.yaml
cockpit dev inspect
cockpit dev tap 'FilledButton["Save"]'
cockpit dev type "hello" --into '@message'
cockpit dev scroll "Activity"
cockpit dev open "myapp://tasks/42"
cockpit dev world apply --file cockpit/worlds/offline.yaml
cockpit dev world status
cockpit dev inspect-style '[key="title"]'
cockpit dev routes
cockpit dev goto /tasks/42
cockpit dev actions
cockpit dev describe-app --namespace auth
cockpit dev app-action setThemeMode mode=dark
cockpit dev wait
cockpit dev screenshot
cockpit dev reload
cockpit dev diagnose --view more
```

设备明确选定后，入口和平台可推断时可以省略；绝不能让宿主平台或 Flutter 默认目标在多
设备之间替你选择。Cockpit 会按 canonical Flutter project 保存一个 active
短小写 base-36 handle，并用 checkout identity 保证隔离；同一项目可以保留不同平台或
target 的多个 handle。需要确认或切换时使用 `cockpit session list`、`cockpit session show
HANDLE` 和 `cockpit dev use HANDLE`。显式 `--session` 只选择当前命令，不会改变已保存
的 active handle；返回的恢复 `next` 会继续绑定这个精确 handle。`dev` 自动使用仅限
本地进程的 yolo Supervisor。Cockpit 不读取
keychain 或 secret store，`--env` 只传给当前进程。

Flutter 检查会直接遍历已挂载的 Element 与 RenderObject，不要求开发者编写
`Semantics`。有界搜索使用 `dev inspect QUERY`，它会返回可直接执行的 `sel`，例如
`#save` 或 `Dialog >> FilledButton["Continue"]`。多个条件取交集，存在歧义时明确
失败而不是猜测；定位建议依次优先稳定身份或精确文本、祖先范围、path，最后才是
稳定序号。交互归属始终明确：合并到祖先的 `Semantics` 不会让被动后代变成可操作
target，处于 `IgnorePointer(ignoring: true)` 或 `AbsorbPointer(absorbing: true)` 下的
后代也不会声明 mutation action。当一个真实可操作的外层行只代理一个被阻断的
selection control 时，
状态挂在外层 target 上；存在多个被代理 control 时不猜测状态。
`dev tree` 返回紧凑的 selector 索引；只有确实需要结构上下文时
才使用 `dev tree --view more` 或 `dev tree --view full`。两种结构视图都会把树写入
artifact，stdout 只返回经过验证的路径。
使用 `dev open URI` 可以通过当前 target 测试自定义 deep link、Android app link、
iOS universal link 或 HTTP(S) URL；之后用 `dev wait` 和 `dev inspect` 验证预期路由
或锚点。
只有系统截图已经证明存在原生阻塞时才使用 `dev recover`；所选应用已经正常获得焦点时，
该命令不会执行任何修改。

`dev scroll TARGET` 会挂载 lazy target、对滚动容器排序，先按指定的初始方向搜索，
触边后自动反向，并按 inner → outer 显示嵌套滚动祖先。默认 `nearest` 会验证真实
hit-test，并可滚动避开固定 Flutter 叠层。成功执行 `dev reload` 会开始新的 runtime
diagnostic generation：旧错误不再让当前证据失败，reload 后的新错误仍会正常报告。

使用 `dev world apply|status|clear|capture` 管理 `cockpit.world/v1` 声明（L1
HTTP/SSE/WebSocket、L2 环境、L3 平台通道、L4 Fixtures 与开放 `extensions`）；
`dev start` 支持 `--world <file>`、`--wait-device` 与 `--isolated`；
`dev describe-app` 支持可重复的 `--namespace <name>` 按命名空间过滤状态贡献者；
加 `--transient` 时变更仅作用于当前运行，不跨热重启保留；`capture`（可选
`--exclude-host`、`--include-binary` 与需配合 `--out` 使用的 `--include-assets`）
可将实时流量抓取为脱敏 YAML 世界文件。使用 `dev inspect-style` 获取单遍实时样式
快照，使用 `dev routes`、`dev goto` 和 `dev actions` 发现并调用
`CockpitAppExtension` 注册的路由适配器与控制动作。

交互录制 2.0 在 `cockpit record start|export` 上均支持 `--token`（配合直连
`--endpoint`）、`--exclude-host`、`--include-binary` 与 `--include-assets`。
`cockpit record start --capture-world` 会在无状态 CLI/MCP 调用之间持久化世界抓取
配置与基线状态；`cockpit record export` 可传入 `--capture-world`、
`--generate-assertions` 和 `--verify`（可选 `--world-out`），同时生成可回放用例
与脱敏 `cockpit.world/v1` 声明。调试时可使用 `cockpit daemon logs --follow` 实时
跟踪追加的 daemon 日志。

## 显式资源 Workspace

`cockpit dev start` 会自动注册对应的 canonical Flutter project，日常开发无需执行
这些命令；CLI 也会在需要时自动启动当前用户的 Supervisor。

只有不从 development session 开始的低层 API、黑盒或资源管理流程，才需要把每个
checkout 显式注册一次：

```bash
cockpit daemon start
cockpit root add --path /work/projects --label projects
cockpit workspace register --root-id <rootId> --path /work/projects/app-a
cockpit workspace register --root-id <rootId> --path /work/projects/app-b
cockpit workspace list
```

## CLI 输出

默认输出为 brief canonical LON。使用 `--view more` 获取更多上下文，使用
`--view full` 获取完整响应。`--format` 支持
`lon|json|yaml|jsonl|path|none`；JSON 适用于 `jq`、JSON-only 消费者和线协议检查。
`--output` 与 `artifact read` 返回已验证的输出路径。

workspace 命令可以显式传 `--workspace-id`。省略时，Cockpit 会用当前目录匹配已注册且
active 的 workspace，并要求结果唯一；不会回退到全局 latest run、active session 或
其他 checkout。在包含多个 Flutter 项目的共同祖先目录中，可使用
`op list --session HANDLE` 通过短 handle 精确解析该 session 的 workspace，无需传递较长的
workspace ID。

```bash
cd /work/projects/app-a
cockpit op list
cockpit case list
cockpit op list --kind system.action --session 2
```

`op run` 只接收类型化 LON、JSON 或 YAML，并且只能执行 Supervisor 已公开的
operation。
descriptor 决定 scope、idempotency、transport 和默认 timeout；只有需要在公开
最大值内覆盖预算时才传 `--timeout`。

```bash
cockpit op run analyze.workspace \
  --workspace-id <workspaceId>
```

## 授权策略

危险 operation、operation safety effect、测试 safety effect 和 production target
都需要显式授权。严格策略文件位于
`COCKPIT_HOME/authorization.json`，daemon 启动时只加载一次。

```bash
cockpit daemon policy validate --file authorization.json
cockpit daemon policy apply --file authorization.json --restart
cockpit daemon policy show
```

本地需要显式全权 daemon 时，使用 `cockpit daemon start --yolo`（或
`daemon restart --yolo`）。该模式只对本次 daemon 进程生效。daemon 已健康运行时，
不带开关的 start/restart 会保留当前授权；daemon 未运行时则使用持久化受限策略
启动。需要明确回到 restricted 时，先停止 daemon 再无开关启动。daemon 状态、
attempt 和 suite 报告都会记录实际 `auth`。

不带 `--restart` 时只能在 daemon 停止状态下应用。默认策略拒绝危险操作、敏感测试
effect，以及 production/unknown target。

quarantined lease 默认持续阻塞资源。先通过公开的 `lease.list` 获取精确身份，再使用
已授权 `reset` effect 的 `lease.recover` 重试 cleanup。`forceRelease: true` 仅允许
解除身份完全匹配的逻辑资源隔离；forwarded port 必须通过真实 cleanup 验证。

## 规范用例回放

先校验文档。开发中的本地文档可直接运行文件；持久共享和 CI 回放再使用文档摘要标识
的 indexed case。

```bash
cockpit case validate \
  --workspace-id <workspaceId> \
  --file example/cases/flutter_login.yaml

cockpit case run \
  --file example/cases/flutter_login.yaml \
  --idempotency-key local-login-001

cockpit case run \
  --workspace-id <workspaceId> \
  --document-id <documentId> \
  --case-id flutter-login \
  --idempotency-key ci-login-001

cockpit run get --run-id <runId>
cockpit run events --run-id <runId> --after-sequence 0
```

run events 使用认证 SSE，支持 `afterSequence` 与 `Last-Event-ID` 恢复，并显式返回
gap、terminal 和 disconnect。artifact 读取使用 `--output` 指定文件；Cockpit 根据
服务端资源校验媒体类型、大小与 SHA-256，不一致时不会落盘。

## Suite 与黑盒 Target

suite 复用已索引 case，并提供依赖 DAG、作用域 fixture、matrix、并发、重试、
fail-fast、恢复，以及 JSON/JUnit/HTML/Markdown 聚合报告。

恢复会持久化 node/attempt 检查点和精确 fixture/row session 绑定。worker 退出时
正在运行的 attempt 会变为 `interrupted`，只有 suite retry 策略允许时才继续；绑定
session 丢失会返回环境失败。

默认的 `restartApp` 隔离会在每个 case 的 attempt fixture 之前执行。只有驱动明确
支持时才使用 `resetAppData`；仅当 suite 设计本身需要共享状态时才显式选择
`sharedSession`。

同一个 locator 中的字段按交集匹配，`fallbacks` 是按顺序尝试的备选定位。Flutter
`dev inspect` 会输出最短且唯一的稳定 selector，依次优先身份或精确文本、祖先范围、
path，最后才是稳定列表序号。原生黑盒 target 在 accessibility 能力明确支持时还可以
使用状态、层级和空间关系约束。运行时
不支持的约束会返回明确错误。
`text` 和 `label` 默认使用 `matchMode: exact`；需要扩展匹配时必须显式选择
`contains`、容忍拼写误差的 `fuzzy` 或 `regex`。多个候选会按当前 route 和匹配质量选择唯一最优项；最高分
并列时返回 `ambiguousTarget`，可增加条件、关系约束或使用 0-based `index` 选择列表项。

```bash
cockpit suite validate --file example/suites/regression.yaml
cockpit suite run \
  --file example/suites/regression.yaml \
  --idempotency-key local-regression-001
cockpit suite run \
  --workspace-id <workspaceId> \
  --document-id <documentId> \
  --suite-id regression \
  --idempotency-key ci-regression-001
cockpit suite report --run-id <runId> \
  --output-dir cockpit-report
```

本地 `--file` 与 indexed `--suite-id` 两种形式不能同时使用。`cockpit case run` 与
`cockpit suite run` 均支持 `--wait-device` 和 `--isolated` 以协调多项目共享设备。

已安装原生应用和其他 system-controlled surface 通过 workspace target 注册；稳定的
平台 app/package id 直接放在 target 上，必要时 case 的 target requirements 可以覆盖。
Android 使用 ADB accessibility 与设备控制，iOS 使用 WebDriverAgent 完成
accessibility 和交互。多设备或多 workspace 并发时，应为每个 target 分配独立 WDA
endpoint。
Linux 树检查使用当前桌面的 AT-SPI accessibility bus。通用 Chromium 页面使用
target 独占的 CDP endpoint；Flutter Web 开发继续使用应用内 Flutter 树。

已安装 Flutter 应用或原生/Flutter 混合栈使用 `targetKind: flutterApp`、真实
`appId`、不绑定 entrypoint，并让 case 运行在 `native` plane。Cockpit 通过 system
accessibility 启动和操作它，同时启用 Flutter-aware 重复 semantics 归一化；原生页面和
内嵌 platform view 仍在同一棵树中。绑定 entrypoint 的 target 只用于开发态可选 bridge，
通过 semantic plane 提供 Widget、route 和 runtime 检查。

```bash
cockpit target register \
  --workspace-id <workspaceId> \
  --platform android \
  --device-id emulator-5554 \
  --target-kind nativeApp \
  --app-id com.example.app \
  --environment test \
  --mode automation \
  --idempotency-key android-target-001

cockpit target register \
  --workspace-id <workspaceId> \
  --platform ios \
  --device-id <deviceUdid> \
  --target-kind nativeApp \
  --app-id com.example.app \
  --wda-url http://127.0.0.1:8101 \
  --environment test \
  --mode automation \
  --idempotency-key ios-target-001

cockpit target register \
  --workspace-id <workspaceId> \
  --platform web \
  --device-id chrome \
  --target-kind browserPage \
  --cdp-url ws://127.0.0.1:<port>/devtools/page/<pageId> \
  --environment test \
  --mode automation \
  --idempotency-key web-target-001
```

使用 `target list` 和 `target get` 恢复已注册资源，使用 `target launch` 激活 target，
使用 `target inspect` 读取实时能力。
已启动的 Flutter 或混合栈 target 可通过 `cockpit target inspect` 返回的 `system`
读取次级 native driver profile。

Flutter target 启动支持重复的 `--dart-define`、`--dart-define-from-file`、
`--flutter-arg`、`--flutter-command`、`--env KEY=VALUE`，以及默认 20 分钟、
最长 31 分钟的 `--timeout`。MCP 和通用 operation 使用相同的嵌套
`launchConfiguration` 字段：`dartDefines`、`dartDefineFromFiles`、
`flutterArgs`、`flutterCommand`、`environment`。Cockpit 管理的启动参数不能被覆盖，
配置值也不会在结果中返回。`--flutter-command` 会替换 dev 启动链路上所有
`flutter` 调用（`devices`、`--version`、`run`、`attach`）；多词前缀请加引号
（如 `--flutter-command "fvm flutter"`）或重复该选项追加参数，普通启动无需设置。
Android 和 iOS 上的 `environment` 只配置 Flutter 构建进程，移动应用进程不会继承
任意宿主机环境变量；应用自身需要读取的值应使用 Dart define 或应用自己的配置通道。

operation descriptor 会公开 `executionMode`、`defaultTimeoutMs` 和
`maximumTimeoutMs`。同步操作阻塞到结果，并用一个 `--timeout` 时长覆盖默认预算。
case/suite 提交是返回 `runId` 的持久化异步 job；`--timeout` 控制整体运行预算
（case 默认 30 分钟、最长 6 小时，suite 默认
2 小时、最长 24 小时）。

case 的 `setup`、主步骤、`finally` 及 suite fixture 都可以使用 `type: system` 与
capability 已公开的 action/parameters，使安装、激活、权限、设备状态和清理共用同一套
安全策略、超时、事件与报告链路。

步骤级 `plane` 可以把 case 默认值覆盖为 `semantic`、`native`、`visual` 或
`coordinate`；未指定时 runtime 根据 action 和 locator 自动选择。Flutter bridge
session 会为同一 target 保留 system driver，使语义 Widget 步骤与 native、visual、
coordinate 步骤可以出现在同一个 case。condition 以及 fragment/if/retry/loop 内的步骤
继承有效 plane，除非自己显式覆盖。

文本控制包含 `copyText`、`eraseText`、`pasteText`；`travel` 按有界的经纬度点序列
执行，并支持 route 或单点延迟。visual locator 指向 workspace 内模板文件；
`assertScreenshot` 指向 workspace 内 baseline，并将 actual、baseline、确定性 diff
文件写入 attempt evidence。baseline 必须按平台、设备或 viewport、像素比和方向等稳定
profile 选择；尺寸不一致代表 profile 错误或布局回归，不会自动缩放。pre/post 取证应由
suite fixture、case `setup`/`finally`、step `evidence` 和显式录屏操作在实际拥有该
生命周期的作用域组合表达。

## Foreground 与无状态 CI

无状态 CI 无需常驻 Supervisor 即可直接执行：

```bash
cockpit init --dry-run
cockpit doctor
cockpit verify --profile smoke --shard 1/3 --output-dir reports --github-summary
cockpit report merge --inputs shard-1,shard-2,shard-3 --out merged-report
cockpit perf compare --baseline base.json --current cur.json --budget budget.yaml --out reports/perf
cockpit perf merge --inputs shard-1/perf.json,shard-2/perf.json --out reports/perf/merged.json
```

`cockpit verify` 读取 `cockpit.yaml`（`cockpit.config/v1`），在进程内无需
`cockpitd` 按 DAG 执行分片，输出规范 `cockpit.report.bundle/v2`（`report.json`、
`junit.xml`、`summary.md`，以及失败时的 `handoff.lon`），支持 `--preflight`
（仅编译、过滤、分片预检而不启动应用）和 `--github-annotations`，并通过宿主机
协调器协调多项目共享设备（`--wait-device` 等待忙碌设备，`--isolated` 在隔离容器
内跳过全局宿主机等待）。`cockpit perf compare` 生成 `perf-diff.json`、
`perf-diff.lon` 和 `perf-trend.html` 并校验性能预算。

由 Supervisor 托管的 foreground 模式与交互模式共用同一 HTTP API 和 worker
boundary。foreground 模式管理 daemon 生命周期，注册传入 checkout，提交
`CockpitRunSubmission` JSON，等待 terminal run truth，并按 outcome 返回进程状态。

```bash
cockpitd \
  --home=/tmp/cockpit-ci \
  --foreground-workspace=/workspace/app \
  --foreground-submission=/workspace/run-submission.json
```

submission 包含规范 case source、idempotency key、inputs 和 required features；
foreground 模式负责填入注册后的 `workspaceId`。

## API Discovery

`CockpitDaemonLifecycleClient.ensure()` 初始化 Cockpit home、校验进程 identity，并返回
当前 discovery。生产客户端随后：

1. 只向 discovery 中的 loopback endpoint 发送 bearer token；
2. 读取 `GET /api/v2/server`；
3. 协商 API major/minor 和 required features；
4. 严格解码公开 foundation DTO；
5. 只调用 advertised `/api/v2` resource 与 operation。

通用 operation 控制序列使用：

```text
GET  /api/v2/server
GET  /api/v2/capabilities
GET  /api/v2/operations
GET  /api/v2/workspaces/{workspaceId}/operations
GET  /api/v2/operations/schema
POST /api/v2/operations
POST /api/v2/workspaces/{workspaceId}/operations
GET  /api/v2/runs/{runId}/events
```

REST 负责命令和资源，认证 SSE 负责可恢复的持久 run event。WebSocket 仅保留给
Flutter Web 内部 bridge，不是公开客户端命令传输。operation invocation envelope
负责 scope、idempotency 和 deadline，`input` 只包含对应 live request schema 声明的
字段。

CLI 和 MCP 共用 `CockpitSupervisorApiClient`，统一处理 1 MiB 响应上限、bounded
pagination、SSE resume、结构化 API error 和 artifact 完整性校验。

## MCP

使用 CLI 命令或独立 executable：

```bash
cockpit serve-mcp
cockpit_mcp
cockpit serve-mcp --profile readonly
cockpit serve-mcp --profile dart
```

```json
{
  "mcpServers": {
    "cockpit": {
      "command": "cockpit_mcp",
      "args": []
    }
  }
}
```

MCP 提供 server、capabilities、roots、workspaces、operations、targets、documents、
cases、suites、workspace runs 和 artifacts 的 bounded resources；tools 覆盖 target 生命周期、
直接开发检查与控制（12 个工具：`dev_inspect`、`dev_inspect_style`、
`dev_describe_app`（支持可选 `namespaces`）、`dev_network_read`、`dev_errors_read`、
`dev_logs_read`、`dev_world`、`dev_routes`、`dev_goto`、`dev_actions`、
`dev_diagnose`、`dev_command`）、
case/suite 验证执行、run list/get/cancel/events、artifact list 和校验式 artifact 文件下载。`run_events`
带有有限读取超时并返回 `afterSequence`，活动中的事件流可以继续恢复而不会无限占用 MCP 请求。所有调用都经过认证
Supervisor HTTP boundary，MCP 进程不直接构造 application services。

profile 用于控制注入的工具域：默认是 `core`，`readonly` 仅暴露严格只读工具
（默认 fail-closed），可选 `dart`、`flutter`、`app`、`e2e` 和 `all`；`flutter` 包含
`dart`，`e2e` 包含 `app`。可重复使用 `--enable`、`--disable` 精确覆盖 feature 或
category。Dart profile 提供 analyze、format、fix、test、LSP、pub、package
URI/search 和项目创建能力，不嵌入也不转发官方 Dart MCP server。

## 客户端边界

公开 `/api/v2` resources、SSE stream、foundation DTO 和 artifact 完整性契约是唯一的
客户端边界。Cockpit Console 和第三方 SDK 必须使用该协议，不能在进程内链接
Supervisor application services。

导出的 `cockpit-report/` 是完整离线 run artifact，而不是 server UI。
`suite report --output-dir cockpit-report` 会下载 manifest 及其声明的全部报告文件，
逐项校验大小和 SHA-256，并在 bundle 完整后才提交目录；目标目录可以不存在，也可以
是现有的真实空目录。
`index.html`
内嵌 CSS、JavaScript 和规范报告数据，媒体使用 bundle 相对路径；`report.json` 是稳定的
单文件渲染输入，根 `manifest.json` 以归属、大小、媒体类型和 SHA-256 覆盖全部导出文件。
基线截图对比内置可交互的离线四模式视觉差异检视器（并排、卷帘、洋葱皮、差异热力图），
支持感知或精确像素比对。客户端必须保持目录结构并校验 manifest，`cockpitd` 无需提供 HTML route。Summary、
Coverage、Executions、Evidence、Diagnostics 和 Environment/files 是同一事实图的
任务视图，不是按人员角色复制出的报告。

协议资料见 [`../../docs/contracts`](../../docs/contracts)，规范 LON/JSON/YAML 用例见
[`example/cases`](example/cases)。
