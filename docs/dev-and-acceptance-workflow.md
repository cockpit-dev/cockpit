# Cockpit 5.0 生产级开发流程与验收流程指南（AI-First 一次成闭环）

> 目标：建立一套**无阻塞、零盲猜、最少往返、一次调用即成**的真实 Flutter 开发与验收闭环，让人类工程师、AI Agent 与 CI/CD 共用同一套确定性契约与选择器语言。

---

## 一、Selector 2.0：又短又准的一等选择器设计

### 1. 选择器优先级与速查表（由短到稳）

| 场景 | 推荐语法（最短） | 说明 | 适用范围 |
| :--- | :--- | :--- | :--- |
| **有显式 ID / Key** | `#save` / `@open-settings-action` | 跨热重载、跨语言、跨重构最稳；直接复用到 `.case.yaml` | `dev` + `.case.yaml` |
| **当前页瞬时操作** | `:1q6sfz` | 来自 `dev inspect` 的 6+ 位活引用，仅限当前可见控件，切页/弹窗后勿复用 | 仅 `dev` |
| **跨组件语义 Role** | `btn["Save"]` / `input["Search"]` / `tab["Inbox"]` | **无需猜具体 Flutter 类名**（自动匹配 Material/Cupertino/自定义按钮、输入框、底栏/Tab、开关、复选框、弹窗等），彻底解决“标题 `Inbox` 与底栏 `Inbox` 冲突” | `dev` + `.case.yaml` (`role:`) |
| **包含 / 模糊短匹配** | `*"Queue brief"` / `~"Save changes"` / `btn*"Run"` | 省略 `[text*=...]` 样板，长度缩短近一半 | `dev` + `.case.yaml` |
| **文本祖先作用域** | `"Verify Drift world seed" >> btn["Open"]` 或 `"Verify Drift world seed" >> "Open"` | 按列表卡片/弹窗标题限定范围，无需知道外层 `Card`/`ListTile` 类名 | `dev` + `.case.yaml` |
| **结构 / 弹窗作用域** | `dialog >> btn["OK"]` / `sheet >> btn["Apply"]` | 小写 `dialog`/`sheet`/`menu`/`list` 走 Role 匹配，PascalCase `Dialog` 走类型匹配 | `dev` + `.case.yaml` |
| **有序同级序号** | `"Open":nth(2)` / `btn["Open"]:nth(2)` | 1-based 视觉序；仅在真正有序列表项下使用 | `dev` + `.case.yaml` |

### 2. 12 种内置规范 Role 与短前缀

| 短前缀 | 规范 Role | 常见别名 | 典型 Flutter 组件覆盖 |
| :--- | :--- | :--- | :--- |
| `btn` | `button` | `button` | `FilledButton` / `ElevatedButton` / `OutlinedButton` / `TextButton` / `IconButton` / `FloatingActionButton` / `CupertinoButton` / `Chip` / 可点击控件 |
| `input` | `input` | `field`, `textfield` | `TextField` / `TextFormField` / `CupertinoTextField` / `SearchBar` / `EditableText` |
| `tab` | `tab` | — | `Tab` / `NavigationDestination` / `NavigationRailDestination` / `BottomNavigationBarItem` |
| `check` | `checkbox` | `checkbox` | `Checkbox` / `CheckboxListTile` / `CupertinoCheckbox` |
| `switch` | `switch` | `toggle` | `Switch` / `SwitchListTile` / `CupertinoSwitch` / `ToggleButtons` |
| `radio` | `radio` | — | `Radio` / `RadioListTile` / `CupertinoRadio` |
| `slider` | `slider` | — | `Slider` / `CupertinoSlider` / `RangeSlider` |
| `dialog` | `dialog` | — | `Dialog` / `AlertDialog` / `SimpleDialog` / `CupertinoAlertDialog` |
| `sheet` | `sheet` | — | `BottomSheet` / `ModalBottomSheet` / `CupertinoActionSheet` |
| `menu` | `menu` | — | `PopupMenuButton` / `PopupMenuItem` / `DropdownMenu` / `MenuAnchor` / `MenuItemButton` |
| `list` | `list` | `scroll` | `ListView` / `GridView` / `CustomScrollView` / `SingleChildScrollView` / `PageView` |
| `text` | `text` | `label` | 被动展示文本（`Text` / `RichText` / `SelectableText`） |

### 3. 零重试四大底座保障

1. **离屏自动显露（Auto-Scroll 默认开启）**：对 `tap` / `type` / `hold` / `double` / `hover` / `focus` / `clear` / `copy` / `paste` / `select` / `inc` / `dec` 使用持久化选择器时，若目标位于视口外（`matchedOffscreen: true`）或因边缘裁切不可点（且未被弹窗遮挡），Cockpit 自动居中滚动并完成操作（返回 `autoScrolled: true`）；如需严格验证“必须已在首屏可见”，加 `--no-scroll`。
2. **报错即自愈（Inline Candidates & Hints）**：遇到 `targetNotFound` / `ambiguousTarget` / `targetNotHittable` 时，默认 `brief` 输出直接携带最多 4 个可直接复制执行的 `candidates`（含短 `sel`、`label`、`role`、`offscreen`/`covered` 标记）与 `hints`，无需再多跑一轮盲猜 `dev inspect`。
3. **条件式确定性等待（`dev wait`）**：支持 `--route` / `--visible`（或位置参数 `[SELECTOR]`）/ `--gone` / `--text` 与 `--network` 组合，彻底消灭 `sleep` 与轮询脚本。
4. **一站式多断言（`dev assert`）**：一次调用并发核验路由、多元素显隐、文本包含、World 规则命中数、零运行时异常与零网络失败。

---

## 二、真实开发流程（AI-Assisted Development Loop）

适用场景：需求开发、Bug 修复、Figma 视觉还原、接口联调、状态复现。

```text
1. 环境与会话就绪 -> 2. 直达目标页与确定性状态 -> 3. 一次交互与条件等待
       ^                                                       |
       |                                                       v
6. 沉淀为回归资产 <- 5. 改码热重载再断言 <- 4. 一键功能/样式/视觉核验
```

### Step 1：一次启动或复用确定性开发会话

```bash
# 首次明确选择设备（绝不盲猜）
cockpit target discover

# 启动并直接注入确定性世界（HTTP/DB/Env/Fixture 从冷启动即就绪；已存在健康会话自动复用）
cockpit dev start --device <deviceId> --world cockpit/worlds/showcase-full.world.yaml
# 如需录制交互沉淀用例，附带 --enable-interaction-recorder
```

### Step 2：读懂当前面或直接瞬移至目标状态（跳过 6 步前置点击）

```bash
# 精简去重后的操作地图（自动折叠与控件同标签的冗余 Semantics/Text 行）
cockpit dev inspect

# 也可查询注册路由与自定义领域动作，直接瞬移并构造数据
cockpit dev routes
cockpit dev actions
cockpit dev goto /settings
# 或：cockpit dev app-action tasks.seed '{"tasks":[{"title":"Demo"}]}'
```

### Step 3：零重试一次交互 + 条件等待

```bash
# 跨组件 Role 精准定位，不怕与 AppBar 标题重名
cockpit dev tap 'btn["Settings"]'
cockpit dev wait --route /settings

# 离屏按钮直接点：自动滚动至屏幕中央并完成点击，无需手动先 dev scroll
cockpit dev tap 'btn["Run check"]'
cockpit dev wait --text "Relay" --network
```

### Step 4：一站式多断言 + 像素/Token 对齐

```bash
# 一条命令同时核验：当前路由 + 关键控件可见 + Loading 消失 + World 规则命中 + 零红屏异常 + 零失败请求
cockpit dev assert \
  --route /settings \
  --visible 'btn["Retry now"]' \
  --text "Relay degraded" \
  --gone "Loading" \
  --world-hit health:1 \
  --no-errors \
  --no-network-failures

# 精确校验字体/字号/字重/色值/几何尺寸（1:1 对齐 Figma Token）
cockpit dev inspect-style 'btn["New task"]'

# 截图并做像素级对齐对比（生成 diff 图；cockpit/baselines/inbox.png 为示例基线路径）
cockpit dev screenshot --save /tmp/actual.png --compare cockpit/baselines/inbox.png --diff /tmp/diff.png
```

### Step 5：改代码 -> 热重载 -> 再次证明

```bash
# 修改业务代码后执行最小闭环（reload 会重置当前代运行时错误计数，同时保留 World）
cockpit dev reload
cockpit dev assert --route /inbox --visible 'tab["Inbox"]' --no-errors
# 仅在涉及初始化/全局状态改动时使用 restart（iOS/Android/macOS/Web 均支持端口预释放与 World 保持）
cockpit dev restart
```

### Step 6：一键将开发态验证沉淀为验收资产

```bash
# 方式 A：冻结真实接口响应为确定性 World 文件
cockpit dev world capture --out cockpit/worlds/feature.world.yaml --exclude-host analytics.example

# 方式 B：用 Recorder 2.0 同步录制用户路径 + 真实网络流量，自动生成 .case.yaml + .world.yaml
cockpit record start --capture-world
# ...执行操作...
cockpit record stop
cockpit record export \
  --out cockpit/e2e/cases/feature.case.yaml \
  --world-out cockpit/worlds/feature.world.yaml \
  --generate-assertions
cockpit case validate --file cockpit/e2e/cases/feature.case.yaml
```

---

## 三、真实生产验收流程（Acceptance & CI/CD Gate）

适用场景：PR 门禁、发版回归、四端（macOS / iOS / Android / Web）视觉与性能验收、无守护进程 CI 执行。

```text
Stage 0: 静态 Preflight 校验 (秒级、零构建成本)
   ↓
Stage 1: 四端/分片无状态 `cockpit verify` (隔离租约 + World + 截图/样式/性能/H.264录屏)
   ↓
Stage 2: `cockpit report merge` 汇总统一报告 + GitHub Annotations / Summary
   ↓ (如有失败)
Stage 3: 读取 `handoff.lon` -> 复制 `reproduceCommand` 回到开发流程一键复现修复
```

### Stage 0：秒级静态 Preflight（先于一切构建）

```bash
cockpit doctor
# 若 cockpit.yaml 位于项目根目录：
cockpit verify --profile smoke --preflight --output-dir reports/preflight
# 若 cockpit.yaml 位于 cockpit/ 子目录（module 模式，如 examples/cockpit_demo）：
cockpit verify --config cockpit/cockpit.yaml --profile smoke --preflight --output-dir reports/preflight
```

在编译 Flutter 前即完成全部 `.suite.yaml` / `.case.yaml` / `.world.yaml` 语法编译、Locator 合法性检查、Secret 声明检查与分片计划输出。

### Stage 1：无状态单进程多端验收（自带设备租约协调，多 Worktree 不打架）

```bash
# macOS 桌面验收（含零 TCC 权限 Flutter 推帧 H.264 录屏）
cockpit verify --profile smoke --platform macos --device macos \
  --output-dir reports/macos --github-annotations

# iOS 模拟器验收（simctl H.264 录屏 + 截图 + 崩溃取证）
cockpit verify --profile smoke --platform ios --device <iosSimulatorUdid> --wait-device \
  --output-dir reports/ios

# Android 模拟器验收（adb screenrecord H.264 录屏 + 截图）
cockpit verify --profile smoke --platform android --device emulator-5554 --wait-device \
  --output-dir reports/android

# Web Chrome 验收（跳过需本机 HTTP 桩的用例或使用 web world）
cockpit verify --profile smoke --platform web --device chrome \
  --exclude-tag requires-world-http --output-dir reports/web
```

- **确定性 World 注入**：在 `cockpit.yaml` 的 `profiles.<name>.world` 中声明默认世界，或通过 `cockpit verify --world <file>` 在单次运行中覆盖它。
- **确定性 CI 退出码**：`0` 全部通过；`1` 断言/性能预算失败；`2` 环境阻塞/设备被占（`deviceBusy`）；`3` 基础设施异常。
- **性能回归门禁**（`cockpit/perf-budget.yaml` 为示例预算文件路径）：
  ```bash
  cockpit perf compare --baseline baselines/perf.json --current reports/macos/perf.json \
    --budget cockpit/perf-budget.yaml --out reports/perf-gate
  ```

### Stage 2：分片报告合并（同 Suite / Profile 多分片汇总）

```bash
# 例：CI 并行执行 --shard 1/2 与 --shard 2/2 后合并为统一验收报告
cockpit verify --config cockpit/cockpit.yaml --profile smoke --shard 1/2 \
  --platform macos --device macos --output-dir reports/shard-1
cockpit verify --config cockpit/cockpit.yaml --profile smoke --shard 2/2 \
  --platform macos --device macos --output-dir reports/shard-2

cockpit report merge \
  --inputs reports/shard-1,reports/shard-2 \
  --out reports/merged
```

产出单一 `index.html`、`report.json`、`junit.xml`、`summary.md`。

### Stage 3：失败自动交接（`handoff.lon` -> 开发态 1 步复现）

任意验收失败时，`cockpit verify` 自动在输出目录生成 `handoff.lon` 与 `handoff.json`，汇总：
- 失败用例/步骤与精确定位诊断（`candidates` / `offscreen` / `overlay`）
- 失败瞬间截图、Diff 图、`.mp4` 视频路径与最近运行时/网络错误
- 可直接复制执行的 `reproduceCommand`

AI Agent 只需读取 `handoff.lon`，执行 `reproduceCommand` 或进入开发态 `dev start --world ...` -> `dev goto ...` -> `dev assert`，即可零盲猜定位并闭环修复。

---

## 四、完全自定义组件匹配指南（四层递进决策树）

面对真实生产 App 中大量脱离 Material/Cupertino 的完全自定义设计系统组件（自定义开关/单选/滑杆、`onTapUp`/`Listener` 按钮、Figma 外置标签输入框、无文字 SVG 图标按钮、自定义 `Overlay` 弹窗、纯 `CustomPaint` 图表/画布），Cockpit v5 按**成本由低到高**提供四层递进机制：

| 层级 | 适用场景 | App 改码量 | 典型写法 / 选择器 |
| --- | --- | --- | --- |
| **L1 零改码自动发现** | 标准 `Semantics(toggled/checked/inMutuallyExclusiveGroup/slider/button)` 包裹自定义绘制；`GestureDetector(onTapUp/onTapDown/onDrag)`、`RawGestureDetector`、非框架 `Listener(onPointerUp)`；类名含语义后缀（`BrandSwitch`/`AppTextField`/`TradeConfirmModal`/`AssetPickerSheet`）；Figma 外置兄弟标签输入框（`Column([Text('Phone'), Container(child: TextField())])`） | **0 行** | `switch["Auto hedge"]`、`radio["Limit order"]`、`slider["Volume"]`、`btn["Fast execute"]`、`input["Order tag"]`、`@lab-brand-switch` |
| **L2 `CockpitTargetMeta` 声明式标注** | 无文字 SVG/Canvas 图标按钮、自定义步进器/仪表盘、非标准命名的 `Overlay` 弹窗/底部抽屉（`TradeOverlay` 等） | **3 行**（生产零渲染开销，`build => child`） | `CockpitTargetMeta(id: 'close', role: 'button', label: 'Close', child: ...)` -> `btn["Close"]`；容器标注 `CockpitTargetMeta(role: 'dialog', ...)` -> `dialog >> btn["Confirm"]` |
| **L3 `CockpitWidgetAdapter` + 虚拟子节点** | 纯 `CustomPaint` 画布（K 线图、柱状图、选座图、自定义富文本/虚拟表格），内部可点区域不是独立 Widget | 在 `cockpit/` 壳工程注册 Adapter（**主 App 仍 0 侵入**） | `TodoProgressChartWidgetAdapter` 暴露 `virtualTargets` -> 支持 `#todo-progress-chart-bar-urgent`、`[role="chartbar"]["urgent priority bar"]`、`*"urgent priority bar"` 及 `:ref` 直接精准触发 `adapter.perform` |
| **L4 坐标/视觉兜底** | 第三方黑盒 PlatformView / WebView / 无任何语义信息的外部画布 | **0 行** | `dev inspect` / `dev inspect-style` 获取精确 `at:"x,y"` -> `dev tap --at x,y` 或 `dev drag --from ... --to ...` |

### 实操建议

1. **优先什么都别改**：先用 `cockpit dev inspect` 验证 L1 自动发现是否已直接给出 `btn[...]` / `switch[...]` / `radio[...]` / `input[...]`。
2. **自定义组件推荐自带 Flutter `Semantics`**：不仅让无障碍完整，Cockpit 会自动将紧包外层的 `Semantics(toggled / inMutuallyExclusiveGroup / slider / label)` 合并到内层 `GestureDetector`/`Listener` 上。
3. **无文字图标或自定义 `Overlay` 弹窗**：直接包一层 `CockpitTargetMeta(role: ..., label: ...)`，既不改变布局也不污染无障碍树。
4. **纯 Canvas 子区域交互**：在 `cockpit/` 开发壳中实现 `CockpitWidgetAdapter`，返回 `virtualTargets`（含 `id`/`bounds`/`role`/`label`/`value`），即可像普通控件一样被 Selector 2.0 定位、断言和点击。
