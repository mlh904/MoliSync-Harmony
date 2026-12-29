# Moli List（原 茉莉同步 MoliSync）· OpenList 手机同步 · 鸿蒙 HAP

原生鸿蒙应用（ArkTS + ArkUI，单 Ability），连接用户自己的 OpenList：
填地址 + Token → 预设「源 → 目标」同步任务 → 一键运行，递归比对、跳过已存在、批量复制、全程看进度。

- 应用名：Moli List（原 茉莉同步 MoliSync）
- 包名：`com.molisync.app`
- 版本：0.3.6（versionCode 100020）
- 目标设备：HUAWEI Mate 70 Pro+（PLA-AL10），HarmonyOS 7.0.0.111 / API 26
- 编译：compileSdk 26.0.1，compatible / target 26.0.0

## 目录结构

```
AppScope/                      应用级配置（bundleName / 版本 / 图标）
entry/src/main/
  module.json5                 权限（INTERNET 等）——监控型架构，不再声明 backgroundModes/dataTransfer
  ets/
    entryability/EntryAbility.ets   全屏 + 安全区 insets 写 AppStorage + 通知深链参数
    api/                        OpenList 网络层
      OpenListTypes.ets             FsEntry / TaskInfo / OpenListFailure（错误分类）
      OpenListClient.ets            HTTP 客户端（list/get/mkdir/copy/remove/task）
    sync/                       同步引擎（可独立测试，不依赖 ArkUI）
      SyncPlanner.ets               纯函数：路径规范化 / 合法性校验 / 比对 / 分批
      SyncEngine.ets                扫描 → 比对 → mkdir → 批量复制 → 轮询 → 重试 / 停止 / 暂停
      SpeedEstimator.ets            速度与预计时间（纯函数）
      TaskQueue.ets                 排队（纯逻辑）
      ServerProgress.ets           第七轮：从服务器 undone/done 任务列表重建进度（按 tid / 源目标路径找回）
    model/                      Models.ets / Format.ets / FailureGuide.ets
    data/                       AppStore.ets（preferences 持久化）、SecretStore.ets（AssetStore 存 Token）、FormStore.ets（卡片绑定）
    ui/                         Runtime.ets（运行管理）+ 各页面组件 + FormBridge.ets / FormConfigPage.ets（卡片）
    pages/Index.ets             根页面：ArkUI Tabs 四页底部导航（底部悬浮沉浸光感材质）+ 全屏子页
    entryformability/EntryFormAbility.ets   桌面服务卡片 FormExtensionAbility
    widget/WidgetModel.ets      卡片纯模型（Node 单测可跑）
    widget/pages/TaskWidgetCard.ets  卡片 UI（2×2 / 2×4 版）
  resources/base/profile/form_config.json   服务卡片定义（task_card，2*2 + 2*4）
tests/                          Node 跑的单测 / mock 集成测试（见下）
docs/API-NOTES.md               OpenList API 字段与路径差异记录
```

## 构建与测试

使用 HarmonyOS Command Line Tools、匹配的 SDK、JDK 和 Node.js 22。将 `COMMAND_LINE_TOOLS_HOME` 指向本机工具根目录。
仓库不包含签名材料。请在 DevEco Studio 中配置自己的签名；如只需未签名包，可在本地移除产品的 `signingConfig` 引用。

```bash
./hvigorw assembleHap --no-daemon
node tests/unit.test.cjs
node tests/integration.test.cjs
```

- `tests/unit.test.cjs`：用官方 SDK 自带 typescript 转译 `entry/src/main/ets` 下的 ETS 纯逻辑文件后在 Node 里执行。
- `tests/integration.test.cjs` + `tests/mock-openlist.cjs`：在 Node VM 里加载真实 `OpenListClient` + `SyncEngine`，
  `@kit.NetworkKit` 的 HTTP 被替换为进程内传输，路由到 mock 的 OpenList dispatcher（不连接真实服务）。
  覆盖：连接验证（401 / 超时 / 解析失败）、分页列目录、第十轮一次性 names[] 批量下发（目录分组 / 超过 100 分片）、
  下发后只读监控、杀 App 模拟后服务器任务齐全、暂停取消全部未完成 / 继续重新扫描补下发剩余、部分下发失败补发、停止取消全部未完成、
  进度轮询、失败重试、删除多余文件、缺失目录 mkdir、legacy task 路由回退、directCopy 校验回退、
  运行前强制刷新（refresh=true）、刷新失败中止、已存在→跳过、getting src object link 超时、无字节进度估算速度、服务器端排队 → 等待/进行中。

## 架构要点

- **api**：`OpenListClient` 统一 `{code,message,data}` 信封解析；`Authorization: <Token>`（**不加 Bearer**，OpenList 文档要求）；
  401 → `auth`，超时 → `timeout`，网络错误 → `network`，非 JSON → `parse`，其余非 200 → `api`。
  任务路由先试 `/api/task/copy/*`，404 自动回退 `/api/admin/task/copy/*` 并缓存结果。
- **sync**：`SyncPlanner.planSync` 是纯函数（新增 / 同大小跳过 / 大小不同覆盖或跳过 / 黑名单优先 / 白名单 /
  删除多余文件清单 / 缺失目录）；`SyncEngine` 每轮开头 `phase='refreshing'` 强制 `refresh=true` 递归分页重扫源/目标，
  再比对 → mkdir → **一次性把全部待复制文件交给 OpenList**：按源/目标目录分组，`/api/fs/copy` 的 `names[]`
  批量提交（单批上限 `COPY_CHUNK_SIZE=100`，超过才分片；全部批次在同一个运行动作内提交完，界面显示下发进度 x/总数）→
  之后 **只读监控** `undone`+`done`（等待=服务器未开始，进行中/成功/失败按服务器状态）→ 失败重试 → 暂停/停止时逐 tid 调 cancel。
  手机端不再按 `task.concurrency` 逐个控制提交节奏（并发由 OpenList 服务器端设置决定）。
  `getting src object link` 停留超 `linkTimeoutMs`（60s）取消并记失败；服务器无字节进度时用已完成文件大小估算速度并标「（估算）」。
  状态计数 5 个互斥桶：等待中 / 进行中 / 成功 / 失败 / 跳过（不再有重复的「其他」）。
- **data**：`AppStore` 用 preferences 存 servers / tasks / records / settings / activeRun，
  以及第七轮的 `serverTasks`（服务器任务 ID 映射）与 `progressSnaps`（最近进度快照，裁成摘要）；
  Token 只放 `@kit.AssetStoreKit`（HUKS 支撑的安全存储），不进 preferences、不进日志。
- **monitoring（第七轮）**：App 是监控/遥控器，不在本地搬数据。`sync/ServerProgress.ets` 用 `GET /api/task/copy/undone`
  与 `/done` 的结果重建详情：先按本地保存的服务器任务 ID 匹配，再按任务名里的源/目标路径找回；查不到就如实标
  `serverMissing`（「服务器无此任务」）。打开 App（Index init / onForeground）、进入作业详情、下拉刷新都会主动查询；
  本地快照只是打开占位，服务器结果一到就覆盖。提交拿到任务 ID 立刻 `addServerBindings` 落盘（不等轮询）。
  不再用 `backgroundTaskManager` 长时任务保活。
- **ui**：`Runtime` 单例管理当前 `SyncEngine`、排队、暂停/继续/停止、通知、未完成运行持久化；
  `pages/Index.ets` 用 ArkUI `Tabs`（barPosition End、barOverlap、`barFloatingStyle.systemMaterial` 一层
  `uiMaterial.ImmersiveMaterial(style: ULTRA_THIN, interactive, lightEffect)`）承载 4 个 Tab：同步任务 / 文件浏览 / 执行记录 / 设置；
  选中胶囊指示器随页滑动 + 按压缩放/光晕 + 切页弹跳（`model/ImmersiveModel.ets` 纯策略，`ui/Immersive.ets` 材质/触觉）。

## 已实现的页面与交互

1. **连接页 / 服务器管理**：名称、地址（自动补 `http://` 并回填可改 https）、Token（InputType.Password 掩码）。
   「测试连接」真实请求 `POST /api/fs/list` 根目录，成功才保存；失败按 401 / 超时 / 连不上 / 非 OpenList 分别提示。
   多服务器：切换（当前）、编辑、删除（二次确认，同时删该服务器的任务和 Token）。
2. **同步任务（首页）**：顶部当前服务器卡片；任务卡（名称、状态徽标 空闲/执行中/排队中/已停用/上次失败、
   源/目标、单向、并发由服务器决定、最近运行）；按钮 运行 / 编辑 / 启用停用 / 删除（二次确认）；右下角 + 新建；空状态引导；
   队列（上移 / 下移 / 取消排队）；「上次运行未完成」提示条（恢复续跑 / 忽略；以服务器为准，服务器正在跑或已结束不弹，忽略按运行记录 ID 落盘永不再弹）。
3. **新建 / 编辑任务**：任务名、启用、方向（单向可选；双向置灰「后续支持」）、源/目标块 + 「切换方向」、
   路径「浏览」打开文件夹选择器（逐级进入 / 返回上级 / 当前路径 / 选择当前文件夹）、高级配置
   （删除多余文件默认关 + 开启二次确认警告、白名单模式 + 后缀、黑名单后缀、并发由 OpenList 服务器决定（不再设 1~2）、大小不一致 覆盖/跳过、重试次数 0~3）。
   保存前 `validateTaskPaths`：同路径 / 目标在源内 / 源为根 都报明确错误。
4. **执行进度页**：4 张统计卡（总文件 / 已同步 / 已跳过 / 失败）、总进度条 + 百分比 + 已处理/总数、
   状态分布环图（五色 + 图例，可按文件数/大小切换，点图例筛选）、平均（有效）/瞬时速度 + 用时 + 「本次预计还需」+ 开始/「本次预计完成 HH:MM:SS」（? 有口径说明）、
   当前文件（文件名、相对路径、大小、单文件进度条 + 「单文件预计还需」，与本次总预计分开）、扫描阶段进度（扫描哪一侧、已发现文件数/目录数、当前路径）、
   文件明细（LazyForEach，状态筛选：全部/等待/同步中/完成/跳过/失败/已取消，每个筛选带计数且与列表长度一致，相对路径完整换行显示、大小、失败原因）、
   原始日志页签（带时间，可复制）、底部 暂停/继续、停止执行（二次确认）、只重试失败项、再次运行、返回。
   失败原因分类（网络/401/源不存在/目标无权限/服务器忙/其他 + 一句建议）。
5. **文件浏览页**：当前服务器目录（文件夹/文件、大小、修改时间）、上级 / 刷新、文件详情弹窗、
   底部「设为任务源」「设为任务目标」→ 选择任务 → 写回任务并校验路径。
6. **执行记录页**：历史运行列表（任务名、开始时间、耗时、总数/成功/跳过/失败、结果徽标），点进看当次明细与日志，可清空。
7. **设置页**：服务器管理入口、全局白名单/黑名单后缀、通知开关（完成 / 失败 / 进度通知 / 声音震动）、「光感与互动」开关（动效 / 触觉）、
   关于（版本、包名、后台边界、隐私）、桌面服务卡片说明（添加方式 / 刷新规则）。
8. **桌面服务卡片（Form）**：`task_card`，支持 2×2 与 2×4（鸿蒙里 4×2 宽版 = `2*4`）。
   左侧当前进行中任务（百分比 / 已完成·总数 / 当前文件 / 本次预计完成），右侧全部同步任务一栏（状态点 + 名称 + 运行键）。
   右侧列表可上下滑动，标题和底部刷新按钮固定。点执行中的任务只读查看进度；空闲任务的运行按钮会打开应用预检并确认。
   手动刷新只查询本次运行，不打开应用、不触发运行；刷新时防连点，失败保留旧数据并显示失败时间。
   **无定时刷新 / 后台轮询 / 保活**：`form_config.json` 的 `updateEnabled=false`、`updateDuration=0`，无 WorkScheduler。
   打开 App / 回前台 / 详情刷新时继续写 `molisync_cardprog` 并更新卡片（原有行为保留）。
   说明：无真机 → 添加、点击、刷新、深浅色均为「未验」。

## 通知与后台

- **第十六轮起**：点击运行后**立刻**发同一条常驻进度通知（`notificationManager.publish`，id=1001，`isAlertOnce`）：
  任务名 / 百分比 / 已完成-总数 / 当前文件 / 预计完成；内容变了才更新（同 key 不发，最小间隔 1.2s，阶段/暂停变化立即发）；
  可用的 `downloadTemplate` 进度条模板（`isSupportTemplate` → `template`）；带「暂停 / 停止」两个 `actionButtons`
  （点开走与 App 内一致的二次确认），点通知用 wantAgent（`molisyncOpenTaskId`）进该任务详情页。
- 完成 / 失败 / 停止时取消进度通知并发结果通知（id=1002）：成功/跳过/失败数；有失败可点开「重试失败项」
  （`molisyncRetryFailed='1'`）；完成通知 / 失败通知 / 进度通知都能在设置里单独关。
- **权限**：首次运行 `requestEnableNotification` 只弹一次（`notifyPermissionAsked` 落盘）；被拒（1600004）后只在 App 内
  提示 +「去设置开启通知」（`openNotificationSettingsWithResult`），不反复弹。
- **监控型边界（如实）**：App 被杀后通知不再更新（服务器继续传），重开 App 对账发现已结束 → 补发结果通知
  （additionalText 标「（重开 App 后补发）」）。
- 后台（第七轮起）：**不做重保活**，不启动 `backgroundTaskManager` 长时任务；`module.json5` 已去掉 `backgroundModes: dataTransfer`。
  真正复制在 OpenList 服务器端，App 被杀/划掉、手机重启都不影响服务器任务。
- **实况窗（Live View）未接入**：官方要在 AGC 申请实况窗服务权益（正式评审约 7 个工作日；调测权益要加调测设备 + Push Token
  满 24 小时），且本地实况窗只在前台创建、更新依赖进程存活，跨进程要靠 Push Kit → 监控型 App 不成立。本轮用系统进度通知
  降级，并在设置→关于里如实写明。
- **桌面服务卡片已实现**（2×2 / 2×4，见上「已实现的页面与交互 8」；真机行为未验）。
- 监控型架构（也写在设置→关于）：手机只下指令、看进度；再次打开 App / 进入详情 / 下拉刷新时主动查服务器
  `undone/done` 重建进度（已完成/进行中/等待/失败 + 百分比 + 估算速度/预计）；本地只存配置、连接、任务 ID 映射、
  最近进度快照。暂停 = 取消服务器端未完成（等待中/进行中）的复制任务（已完成保留），继续 = 重新扫描比对后把剩余文件再次一次性下发；
  停止 = 取消全部未完成服务器任务并结束本次运行；暂停/停止都二次确认并写明会取消服务器任务。

## 0.3.6 测试版

- 在 GitHub Releases 获取 `OpenListSync-v0.3.6-test.hap`（调试签名，安装受调试设备授权限制）。
- SHA-256：`a1a67f7731f7529f0a49864d3a486647f2819dd4efd83362ba331b0c8d2fc18e`。
- 使用 Moli List 名称与新图标；修正速度基线、滚动平均和预计完成时间；优化桌面卡片的列表、刷新按钮及应用内滚动回弹。
- 首次使用前展示隐私说明，未同意时不连接 OpenList。可在设置的关于页面查看隐私政策。

## 第八轮：预计完成时间按「本次总任务」算

- 口径：本次总剩余字节 = 所有「等待」文件大小 + 「进行中」文件未传部分（大小 × (1 - 进度)）；
  本次预计还需 = 剩余字节 ÷ 平均（有效）速度；本次预计完成 = 现在 + 本次预计还需。
- 平均（有效）速度 = 已传字节 ÷ 有效传输时长（只累计 copying/retrying 且未暂停/未停止的时段，剔除扫描、比对、暂停/等待），
  并做指数平滑；瞬时速度只展示、不参与 ETA；有效样本不足（有效传输 < 2 秒或 < 2 个样本）→「估算中」。
- 进度页文案：「本次预计还需 X」「本次预计完成 HH:MM:SS」；当前文件卡片里另有「单文件预计还需」（单独标注）；
  完成/暂停/停止后预计区显示实际用时与完成时刻。
- 修复：文件明细「全部」筛选此前因空态判断读的不是响应式状态而一直显示「没有符合筛选条件的文件」；
  现每个筛选带计数，且与 `filterRunItems` 的列表长度一致（全部 = 全部文件）。

## 第九轮：重开只读恢复，绝不自动扫描打断服务器任务

- **查看进度是只读的**：打开 App、进入任务列表、点进作业详情、下拉刷新，只向 OpenList 查询复制任务进度
  （`undone` / `done`），绝不触发源/目标强制扫描、绝不重新提交、绝不取消服务器任务。
- **强制扫描只在用户明确点「运行 / 继续 / 只重试失败」时发生**，且运行前先查服务器是否已有该任务未完成的复制任务：
  有 → 先提示「服务器已有进行中任务」，默认「只看进度」不重复提交，用户确认「仍要续跑补提交」才续跑。
- **找到正在跑的任务**：任务卡显示「进行中 · 服务器」徽标 + 百分比 + 当前文件摘要（只读查询得到），点卡片进详情；
  执行记录页「进行中记录（服务器）」置顶；本地状态丢失/重装 → 打开时按源/目标路径把服务器复制任务匹配回同步任务，
  自动恢复徽标与详情；匹配不到的在执行记录页单列「服务器任务」可点看。
- 详情页顶部：「进度来自 OpenList 服务器 · 更新于 HH:MM:SS」；刷新按钮 / 下拉刷新只刷新进度查询。
- 暂停/停止仍只在用户明确点击时取消服务器任务（第六轮语义）。

## 第十轮：一次性全部下发给 OpenList，App 只监控

- 点「运行」：先强制刷新源/目标目录（`refresh=true`）、比对出全部待复制文件，然后**一次性**把全部文件下发给 OpenList：
  按源目录/目标目录分组，用 `/api/fs/copy` 的 `names[]` 批量提交（单批上限 `COPY_CHUNK_SIZE = 100`，超过才分片）；
  全部批次在同一个运行动作里提交完（提交阶段**不等**任何一个服务器任务完成），界面显示 **下发进度 x/总数**。
- 提交完成 → App **纯监控**：只读查询服务器复制任务进度（`undone` / `done`）。删后台 / 杀 App / 重启都不影响：
  OpenList 服务器自己排队把全部文件传完；重开只读恢复（第九轮原则）。
- 并发：不再由手机逐个控制提交节奏。任务编辑里的「并发数 1–2」已改为提示 **「并发由 OpenList 服务器决定」**；
  下发时不再限制（`task.concurrency` 不参与调度）。等待 = 服务器未开始（pending），进行中/成功/失败按服务器状态。
- 全部服务器任务 ID 与文件映射（`ServerTaskBinding`）在下发后立刻落盘（每个批次拿到 ID 就 `persistBindings`）；
  本地丢失按源/目标路径从服务器找回（第九轮）。
- 暂停语义：**暂停 = 取消服务器上未完成的复制任务（已完成保留）**，继续 = 重新扫描比对后把剩余文件再次一次性下发；
  停止 = 取消全部未完成并结束本次运行。暂停/停止都二次确认并写明会取消服务器任务。
- 下发中途失败：已下发的继续传，未下发的列出失败原因（「下发失败：…」）并可 **一键补下发**（`补下发未下发文件（N）`），不整批回滚。
- 运行前防重复（第九轮）不变：服务器已有进行中任务默认只看进度不重复下发。

## 第十一轮：修复「上次运行未完成」横幅误弹

- **状态以服务器为准**：服务器上该任务还有进行中复制任务（`serverSummary.inProgress`）→ 绝不显示「上次运行未完成」横幅，
  本地旧的未完成记录自动对账消除（`reconcileResumeHint` → `clearActiveRun`）；服务器任务全终态 → 同样消除。
- **横幅只在真未完成时出现**：服务器无进行中任务、也找不到服务器任务（`serverMissing`）且本地有未完成运行记录时才提示恢复续跑；
  还没向服务器对账（summary 为空）/ 本机正在跑该任务 → 不弹。`decideResume` / `reconciledResumeRun` / `resumeBannerFor` 为纯函数。
- **忽略持久生效**：`AppStore.ignoredRunIds`（preferences `ignoredRunIds`）按运行记录 `runId` 落盘；同一条记录刷新/重开/轮询永不再弹；新记录仍可弹。
- **恢复续跑走既有流程**：`consumeResumeHint()` → `runTask` → `probeServerInProgress` 先查服务器防重复 → `enqueueTask` → 扫描比对 → 一次性补下发剩余。
- **横幅数字以服务器为准**：`resumeBannerFor` 的已完成数 / 停在文件用对账后的服务器摘要刷新（不再显示 0/152 旧快照）。
- 新增回归：服务器进行中不弹横幅、忽略持久不复弹、真未完成才弹、恢复续跑防重复；原 96 个测试（一次性下发/重开只读/ETA/明细/暂停停止/Dock 无药丸）全部仍过。

## 第十二轮：进行中任务按钮 + 桌面卡片改版

- **任务列表**：服务器对账有进行中任务 → 徽标「执行中」（不再「上次已停止」），主按钮「查看进度」直达详情；
  「运行」降为次要按钮（走 `probeServerInProgress` → `confirmServerInProgress` 防重复确认，默认只看进度）；无进行中时主按钮才是「运行」。
- **桌面卡片改版**：左侧大区显示当前进行中任务（任务名 / 百分比 / 已完成·总数 / 当前文件 / 本次预计完成），无进行中时显示空闲与上次结果；
  右侧每个同步任务一栏（状态点 + 任务名 + 运行按钮）。点左侧/栏身只读进 App 详情；点运行按钮只带 taskId 打开 App，由 App 内预检 + 确认后才下发。
  卡片不轮询，顶部标注「HH:MM 更新」；App 打开/回前台/点刷新查询服务器后写入 `molisync_cardprog` 并 `updateForm` 刷新卡片。
  2x2 精简（左进度右任务栏 1:1，旧版最多 3 栏）/ 2x4 完整（3:2，旧版最多 5 栏）。`call_run` 直通路径已移除。

## 第二十二轮：速度曲线与速度 / ETA 口径修正（0.3.5）

- **速度口径**：`SpeedSampler` 重写为「首次观测只做基线 → 相邻观测 Δbytes ÷ 单调时钟 Δt 得原始瞬时 →
  最近 3 个有效值中位数 = 绿线瞬时 / 近 3 分钟滚动平均 = 蓝线平均」；间隔 > max(10s, 3×近 5 次中位间隔) /
  回退 / 跳变超剩余 → 丢弃并断线重设基线；纵轴 = max(now, avg)×1.2 取整，峰值 = 平滑瞬时峰值（只标一次）。
- **ETA**：本次剩余 ÷ 近 3 分钟滚动平均（样本足够才给），否则「估算中」；单文件同一口径；暂停归零显示已暂停。
  引擎只给 syncedBytes / remainingBytes（skipped 不计、completed 只计一次、copying 按 % 折算），旧 EtaTracker 删除。
- **测试**：118 unit + 40 integration = 158 全过。**产物**：`OpenListSync-v0.3.5-test.hap` 2,372,024 bytes
  sha256 `5a3f4670fcffe0e32f82fcd98f1433c042e65edc70508a4fafb4f6378edeb3b6`，verify-app success，0.3.5 / 100019。

## 第二十一轮：华为上架自检 UX 整改（0.3.4）

- **图标 ≥12vp**：全仓 125 处 `SymbolGlyph` 按 SDK `HMSymbolVF.ttf` 的 hmtx advance 实测宽高校验
  （`chevron_left/right` advance=500 → 宽=fontSize×0.5，其余 advance=1000 → 宽=高=fontSize）。
  云测 7×14vp = `ui/TasksPage.ets` serverCard「管理」右侧 `chevron_right` fontSize 14 → 已改 24（12×24）。
  所有 chevron_left/right 一律 fontSize 24；`circle_fill` 状态点 9/10 → 12；widget `arrow_clockwise` 11→12、
  `play_fill` 10→12、`circle_fill` 6/8→12。白名单为空（无保留项）。可点区域未缩（原 40/44 按钮 / responseRegion 保留）。
- **边界回弹 edgeEffect**：13 个可滑动容器（11 文件）统一
  `.edgeEffect(EdgeEffect.Spring, { alwaysEnabled: false })`（Scroll 默认 None → 显式 Spring；List 也显式写明；
  `alwaysEnabled:false` 防不足一屏假滚动）。不含嵌套滚动容器（无）；Refresh 三页保留下拉刷新并各有刷新按钮兜底。
- **测试**：114 unit + 40 integration = **154**（新增 2 round 21 静态断言：图标宽度审计 + edgeEffect 全仓覆盖）。
- **产物**：`build/outputs/default/MoliList-v0.3.4-release.app` 701,440 bytes
  sha256 `b735c3506c872ab72add143ee5f91c11fffb73fbeb13c2754b7553c98e370f7e`；
  `OpenListSync-v0.3.4-test.hap` 2,370,544 bytes
  sha256 `a42c1e3d70ec4b937bdec9766cdd41a7f2bdc728cb07d2faa70e8aecbb89df2d`；两包均 `verify-app success`；
  versionName 0.3.4 / versionCode 100018 / bundleName com.molisync.app；图标 v3 不变。

## 第二十轮：发布签名 .app 上架包 + 审核合规自查（0.3.3）

- **发布签名**：`build-profile.json5` 的 `default` 产品 `signingConfig: "release"`，输出名 `MoliList-v0.3.3-release`。
  本地签名配置及材料不纳入版本控制。
- **产物**：`build/outputs/default/MoliList-v0.3.3-release.app`，**700,892 bytes**，
  sha256 `87496a8f7f16b534add629c2eb81e6c54afa0ed5057c2e393d798c3ed53278cd`；
  versionName 0.3.3 / versionCode 100017 / bundleName com.molisync.app。
  `hap-sign-tool verify-app` → verify-app success（Signing Block v3，SHA-256 digest true）；Profile：`type=release`、
  `app-distribution-type=app_gallery`、`bundle-name=com.molisync.app`，有效期 2026-12-25 ~ 2029-12-25，证书链到 Huawei CBG Root CA G2。
- **隐私合规**：新增 `model/PrivacyModel.ets`（政策文本 / 同意判定）+ `data/PrivacyStore.ets`（卡片进程只读同意版本）。
  `Index.ets` 首次启动未同意 → 只显示隐私说明弹窗（不调 `onAppLaunch` / `refreshAllTaskProgress`，不弹授权、不联网）；
  同意 → `AppStore.savePrivacyConsent` 落盘 + `Runtime.markPrivacyConsented` → 继续正常启动；不同意 → `terminateSelf()`。
  `Runtime.ets` 的 `onAppForeground` / `refreshAllTaskProgress` / `onAppLaunch` 入口均有 `hasPrivacyConsent()` 闸门；
  `EntryFormAbility` 手动刷新前先 `PrivacyStore.readConsentVersion`。关于页新增「查看隐私政策」入口（完整政策 sheet）与
  联系邮箱 **Aa270970@163.com**（点击复制）。权限仅 INTERNET + VIBRATE，各有具体 `reason` 资源与 `usedScene(inuse)`。
- **测试**：112 unit + 40 integration = **152 全过**（新增 2 个 round 20 单测：隐私同意/启动闸门/卡片闸门/关于页/权限 reason；
  签名配置可切换 + 签名材料与口令不进仓库）。

## 第十九轮：新图标 + 改名 Moli List + 上架准备自查（0.3.3）

- **图标**：由授予的 `molisync-icon-v3-1024.png` 生成鸿蒙分层图标（前景透明 RGBA / 背景纯白 RGB，均 1024×1024）
  与各尺寸（startIcon 256、app_icon 256、app_icon 48/72/96/128/192/512、docs/icon-assets 预览）；
  AppScope + entry 两侧同步；关于页新增 `Image($r('app.media.app_icon'))`；EntryFormAbility 配 `icon: $media:layered_image`；
  前景主体约 80% 宽在安全区、宽高比未拉伸、小尺寸无黑边（`scripts/gen_icons.py` 纯 Python 生成）。
- **改名**：应用显示名 / 桌面卡片名 / 关于页 / 通知标题 / 设置页品牌 → **Moli List**；包名 `com.molisync.app` 不变，仓库名未动。
- **上架自查**：版本 0.3.3 / versionCode 100017；权限只剩 INTERNET + VIBRATE（删未使用的 GET_NETWORK_INFO）；
  「Token 只存本机安全存储，不写日志、不上传第三方、不随日志导出」文案齐全；上架还缺的（截图/介绍/隐私政策等）见 PROGRESS 第十九轮。
- **测试**：110 unit + 40 integration = 150 全过（新增 3 个 round 19 单测：改名资源 / 图标资源 / 上架自查）。
- **产物**：`OpenListSync-v0.3.3-test.hap`，2,310,115 bytes，sha256
  `ad81aa92781019b57a99bbb26e940950aa5ae6acb69a777046b80c3713fe0a6e`，调试签名（verify-app success）。

## 第十八轮：速度曲线真数据 + 首次打开主动请求通知授权 + Dock 官方 HDS 沉浸光感（0.3.2）

- **速度曲线根因**：服务器快照把 `speedNow` 写死 0（`ServerProgress` 里「只展示平均，瞬时显示 —」），`speedAvg` 只是粗估；
  没有「相邻两次轮询字节差 / 时间差」真实采样 → 曲线只有顶部平均线 + 底部瞬时 0 线、没有刻度/峰值；采样不足也不出数。
- **修复**：新增 `sync/SpeedSampler.ets`（每次轮询记录 时间 + 已完成字节；瞬时 = 相邻采样字节差/时间差，EMA 0.4 平滑 +
  单次尖峰 4× 封顶，停滞 = 0；平均 = 本次已完成字节 ÷ 已用时；近 3 分钟窗口 180000ms / 120 点；`reset()`）；
  `Runtime.recordSpeedSample` 对 serverDriven 的 copying/waiting 快照真实采样并回写 `speedAvg/speedNow/eta`（详情/通知/卡片同口径）；
  `ProgressPage.drawSpeedChart` 画纵轴刻度（0/半/上界，MB/s）+ 横向参考线 + 峰值标注 + 平均/瞬时双折线（纵轴上界映射）；
  采样不足显示「正在采集速度数据…」占位不画假线；`speedNowText()` 有 2 次采样即出数、停滞显示 `0 MB/s`；
  新运行 `resetSpeedSampling`、重开 App 曲线从新采样开始并诚实标注。
- **通知授权根因**：旧版只在 `launch()` 才请求权限，首开不弹；没问过被映射成 `unknown` → 「未授权（未知）」；
  没有再次拉取按钮；发布记录只在内存；升级后首次无触发。
- **修复**：三态 `granted / unasked / denied`（删掉「未授权（未知）」）；`shouldRequestNotificationOnLaunch` 首开 / 升级后首次
  （版本变了）且未授权 → `Runtime.onAppLaunch` → `maybeRequestNotificationOnFirstOpen` → `requestEnableNotification`；
  授权成功 `republishActiveProgress()` 立刻补发进行中任务的进度通知；设置页「开启通知授权」按钮（`shouldShowNotificationGrantButton`）
  + 被拒时「去设置开启通知」（`isNotificationPermanentlyDenied`）；`AppStore.notifyLastResult / notifyLaunchPromptVersion` 真实落盘。
- **Dock（ROUND18_ADDENDUM，官方优先）**：查 harmonyos_developer_knowledge → 官方 `HdsTabs`（`@kit.UIDesignKit`）+
  `barFloatingStyle({ systemMaterialEffect: { materialType: ADAPTIVE, materialLevel }, lightColor, barSideMargin, barBottomMargin })`；
  `hdsMaterial.getSystemMaterialTypes()` 不支持 IMMERSIVE 时降级 SMOOTH；API 26 可用、无需特殊权限/AGC 权益；
  删自绘 `radialGradient` / `buildDockMaterial` / `uiMaterial` 黑灰团；保留按压缩放、切页弹跳、选中只靠图标+品牌色+加粗（无药丸）。
- **测试**：`node tests/unit.test.cjs` → **107 / 107**；`node tests/integration.test.cjs` → **40 / 40**；合计 **147 全过**。
  新增 6 个 round 18 单测（采样速度计算、平滑防尖峰、曲线数据点/刻度/峰值、三态、首开授权触发、发布记录落盘）。
- **版本 / 产物**：0.3.2 / versionCode 100016；`OpenListSync-v0.3.2-test.hap`，1,992,007 bytes，sha256
  `f2faa7cb4139ef3584deecc6f4fb5879a5dc948718d032e7f086f0f151aed66f`，调试签名（verify-app success）。
- **未真机验**：曲线观感/采样平滑手感、首次授权弹窗与允许后补发、系统设置返回三态、HdsTabs 光感深浅色/松手消退/帧率等。

## 第十七轮：修复详情页无法下滑 + 通知栏进度根因修复（0.3.1）

- **详情页根因**：旧 `ProgressPage.build()` 是不可滚动的 `Column(height 100%)`，里面塞了进度环/数字卡/状态分布/速度曲线/
  速度·时间/当前文件/tabs/筛选等大量固定高度子项，再 `List().layoutWeight(1)` → 明细 List 被挤到 ~0、溢出被裁掉，
  没有任何整页滚动容器 → 滑到速度曲线/平均速度就到底（用户截图）。
- **修复**：整页改成**单一滚动容器** `Refresh { List { ListItem(表头…筛选) + LazyForEach 明细行/日志行 ListItem + 空态/提示/8vp 留白 } }`，
  不再嵌套 List（明细区与整页同一个手势，一路可达底部）；暂停/停止操作条移到 List 之外固定可见；容器底部 `navInset + 12`
  安全间距；速度曲线仍 84vp、无数据时不画（文字占位）。`TasksPage` 列表底部 `90` → `navInset + 92`；
  其他页面（浏览/记录/设置/编辑任务/服务器/卡片预览/文件夹选择）逐一核对已有 Scroll/List + navInset。
- **通知根因（0.3.0 通知栏没通知）**：① `launch()` 里权限请求与 `notifyProgress` 并发 → publish 时还没授权（1600004）；
  ② `publish().catch(() => {})` 错误全被吞；③ 发布**之前**就写 `progressNotifyMemory` → 同 key 永远被当「已发过」；
  ④ `notifyPermissionAsked` 在请求之前就落盘 → 失败后再不请求；⑤ 权限/发布结果无观测处；⑥ 回前台不补发。
- **通知修复**：`requestNotificationThenPublish()` 先 await 权限再发；asking 期间不发；只有 publish **成功**才写已发记忆 /
  记录结果（失败 1.2s 节流重试，不污染记忆）；`ensureNotificationPermission` 只在真结果后落盘；`publishFinishedSpec` 同样 await；
  AppStorage `msNotifyPermission/…Label/msNotifyResultText` → 设置页显示「通知权限：…」+「最近一次通知：成功/失败原因+时间」；
  新增 `ensureProgressNotification()`（`getActiveNotifications` 查 1001，缺则补发）、`onAppForeground()`（回前台同步权限→刷新→补发）、
  `republishActiveProgress()`（从设置开启通知回来立即补发）；`EntryAbility.onForeground()` → `runtime.onAppForeground()`。
  通知语义（id 1001、isAlertOnce、downloadTemplate、暂停/停止按钮、完成/失败通知、开关默认 true）未变。
- **测试**：`node tests/unit.test.cjs` → **101 / 101**；`node tests/integration.test.cjs` → **40 / 40**；合计 **141 全过**。
  新增 3 个第十七轮单测（详情页单一滚动容器+区块顺序+操作条在 List 外+84vp 曲线；各页面可达底部+navInset 底部安全间距；
  通知根因回归）。未回归：通知进度、UI 美化、手动刷新本次口径、无自动后台刷新、一次性下发、横幅、ETA、Dock 无药丸。
- **版本**：0.3.1 / versionCode 100015。**产物**：`OpenListSync-v0.3.1-test.hap`，**1,964,203 bytes**，
  sha256 `c4074d97f3361575d7fb623f0b3787c0ca0a18888b5cca4872745dffd2e0a7ea`，调试签名（`verify-app success`）。
- **未真机验**：真机整页滑动的手感 / 滑到底最后一行是否被 Dock、手势条盖住（insets 是否与真机一致）；真机通知栏是否出现
  该条通知、downloadTemplate 进度条与两枚按钮显示/点击、首次权限弹框流程；回前台 / 从设置开启通知后 `getActiveNotifications`
  是否能查到并补发；通知渠道同 id 更新与 isAlertOnce；大字体 / 小屏布局。

## 第十六轮：UI 美化 + 通知栏进度（0.3.0）

- **官方结论（harmonyos_developer_knowledge MCP）**：实况窗 Live View Kit 需 AGC 实况窗服务权益（正式评审约 7 个工作日，调测权益要
  加调测设备 + Push Token 满 24 小时），本地 `startLiveView` 仅前台可创建、更新依赖进程，跨进程靠 Push Kit → **不接实况窗**，
  降级系统进度通知并如实标注。进度通知官方：`publish` 同 id 即更新同一条、`isAlertOnce`、`downloadTemplate`（title/fileName/
  progressValue，先 `isSupportTemplate`）、`actionButtons` 最多 2 个、带 wantAgent/按钮时点击先展开按钮；`isOngoing`/`isUnremovable`
  预留未支持（不宣称「不可清除」）。权限：`isNotificationEnabled` / `requestEnableNotification` 只弹一次（拒 1600004）/
  `openNotificationSettingsWithResult`。
- **UI**：详情页顶部 124vp 进度环（百分比居中）+ 当前文件（最高层级）+ 减重数字卡；速度曲线（近 3 分钟 平均/瞬时，点数 < 2 或
  max ≤ 0 不画 →「暂无速度曲线」，不画假线）；任务卡首字母封面块（8 色稳定 hash，同名同色）、状态徽标、进度条、源→目标一行省略、
  查看进度/运行主按钮；深色模式跟随系统（`ConfigurationConstant.ColorMode` → `onConfigurationUpdate` → `msDarkMode`，两套 palette、
  文字对比度 ≥ 4.5、`resources/dark/element/color.json` 启动背景 #0E1116 防白闪、Dock 光晕/高光线走深浅资源）；
  文件明细按文件夹折叠（完成 x / 共 y）+ 筛选共存 + 搜索文件名；`model/DesignTokens.ets` 统一间距/圆角/字号。
- **通知**：`model/NotificationModel.ets`（进度/完成通知内容、防刷屏指纹、权限四态、二次确认共享常量）、`ui/Runtime.ets`
  （`notifyProgress` / `notifyFinished` / `maybeNotifyReopenedResult` / `ensureNotificationPermission` / `openNotificationSettings`
  / `speedHistory`）、`EntryAbility.consumeWant`（`molisyncOpenTaskId` / `molisyncNotifyAction` / `molisyncRetryFailed`）、
  `Index.consumeOpenTask` / `consumeNotifyAction`、`SettingsPage` 权限提示 + 开关、`ProgressPage` 权限提示条 + 失败重试监听。
- **测试**：`node tests/unit.test.cjs` → **98 / 98**；`node tests/integration.test.cjs` → **40 / 40**；合计 **138 全过**。
  新增 8 个第十六轮单测（通知内容绑定 / 防刷屏 / 完成失败通知 / 权限拒绝路径 / 深色配色 / 明细折叠筛选 / 进度环数据 / 任务卡封面）。
- **版本**：0.3.0 / versionCode 100014。**产物**：`OpenListSync-v0.3.0-test.hap`，**1,933,218 bytes**，
  sha256 `d2f2363342595b79c2d6e1ff5811a34f0c413b3e37262b04231a6727a38eb49d`，调试签名（verify-app success）。
- **未真机验**：通知样式 / 模板进度条 / 按钮折叠 / 权限弹框 / 去设置返回 / 常驻通知可被清理；`isSupportTemplate` 真机返回值；
  通知按钮 → WantAgent → App 内确认链路；深色跟随系统与启动不白闪；Canvas 环/速度曲线帧率；折叠后的长列表帧率；大字体布局。

## 第十五轮：修复桌面卡片左下角文字重叠（0.2.3）

- **用户真机截图**（0.2.2）：桌面卡片左下角「当前文件 / 预计完成 / 点按提示」挤在一起重叠；预计完成显示「即将完成」与实际进度不符。
- **根因**：① 卡片左侧 `leftBlock` 用固定 `height('100%')` + `Column(space:2)` 硬塞标题/百分比/进度条/文件/ETA/提示，宽版可用高度只有 ~74–90vp，六行放不下就溢出叠字；2x2 又直接隐藏了 ETA。② `WidgetProgressInput.etaAt` 在 `SyncEngine` / `ServerProgress` 里是 **ETA 计算时刻**，旧 `cardEtaText` 却把它当「预计完成时刻」：只要 `now > etaAt` 就显示「即将完成」——几乎立刻就变成「即将完成」。卡片数据也没带 `etaSeconds`。
- **修复**：新增 `widget/CardLayout.ets`（纯几何约束）：六行逐行排版（任务名 → 百分比 → 进度条 → 当前文件 → 预计完成 → 点按提示），每行显式 `lineHeight`（行框 ≥ 字号）+ `lineGap`；2x2 用紧凑字号、宽版大一号；宽版移除顶部独立「茉莉同步 + 更新时间」标题行（任务栏已有「任务 N · HH:MM 更新」）腾高度。
  - 2x2（158vp 参考高）：padding 12 / 间距 4 / 刷新条 22 → 可用 108vp；六行共 85vp（整卡 12×2+85+4+22=135 ≤ 158）。
  - 2x4（同 158vp 高）：padding 16 / 间距 4 / 刷新条 26 → 可用 96vp；六行共 91vp（16×2+91+4+26=153 ≤ 158）。
  - 长文件名 `maxLines(1)` + `Ellipsis` 单行截断不撑高；左侧全部 `sys.color.*` 系统色（深浅色跟随）；右侧任务小栏与右下角刷新按钮结构/热区/位置未变。
- **预计完成口径**（与 App 详情 `ProgressPage.etaClock` 一致）：`WidgetProgressInput` / `WidgetLiveView` 增加 `etaSeconds`（`Runtime.recordCardProgress`、`FormBridge.publishLive`、`CardRefresh.buildCardRefreshProgress` 三处带上 `snapshot.etaSeconds`）；
  `cardEtaCompleteAt(etaAt, etaSeconds) = etaAt + etaSeconds×1000`；`本次预计完成 HH:MM`，算不出（无 etaAt / etaSeconds 缺失或 ≤0）→ `本次预计完成 估算中`；2x2 用同口径短文案 `预计 HH:MM` / `预计 估算中`。模型里不再有「即将完成」。
- **回归测试**（+3 unit）：`CardLayout` 六行基线不交叠 / 行框 ≥ 字号 / 总高度 ≤ 158 预算（2x2、2x4）；`TaskWidgetCard` 六行顺序与 `lineHeight` 使用、长文件名省略、右栏/刷新几何未变、无硬编码黑白；ETA 文案口径（正常/缺失/NaN/多档秒数）、公式与 App 详情一致、链路 `etaSeconds` 三处。
- **测试**：`node tests/unit.test.cjs` → **90 / 90**；`node tests/integration.test.cjs` → **40 / 40**；合计 **130 全过**。未回归：手动刷新本次运行口径、无自动后台刷新、一次性下发、横幅、ETA、Dock 无药丸。
- **版本**：0.2.3 / versionCode 100013（AppScope/app.json5、SettingsPage 关于与日志导出同步）。
- **产物**：`OpenListSync-v0.2.3-test.hap`，**1,780,889 bytes**，sha256 `638aaa1120332f4c699e23e9fd0d81ee04c118f18a54399bda7ff65fb13159c5`，调试签名（`verify-app success`）。
- **未真机验**：卡片 158vp 高是官方文档样例 → 真机不同机型实际高度/字体放大（大字体）下六行是否仍不重叠；`lineHeight` 在真机 ArkUI 文本渲染的精确行框；长文件名省略号观感；深色模式；宽版去掉「茉莉同步」标题行后的观感；`etaSeconds` 经 `publishLive` / 手动刷新到卡片的时延。

## 第十四轮：修复桌面卡片手动刷新无效（0.2.2）

- **根因**：① `ServerProgress.buildServerSnapshot` 在 `refs` 空 / ID 缺失时把服务器上源/目标根匹配的**全部**复制任务（含 164 条历史）算进 total → 114 被撑成 278（70%）；卡片刷新与 App 详情共用。② 旧 `buildCardRefreshProgress` 对 `serverMissing` 也写回 `snapshotAt=now` 的 placeholder → 「只改时间不改数字」。③ `WidgetModel.liveFor` 旧 live（8%, 9/114）压过刚写的服务器进度。
- **修复**：只按**本次运行**对账。新增 `RunScope { taskId, runId, serverId, startedAt, endedAt, dispatchTotal, tids }` 随运行落盘；`buildRunScopedSnapshot` 先按本次运行 tids 集合，ID 丢失按 源/目标路径 + 本次运行时间窗（±5 分钟余量）匹配，**总数固定为本次下发数**、不超 dispatchTotal、不算历史；App 详情 `Runtime` 三处查询同口径；`serverMissing` 直接跳过不写回；写服务器进度时 `clearLive` + `liveFor` 时间比较；失败原因分类（连不上 / 登录失效 / 无任务）保留旧数据；成功提示「已更新 N 条」。
- **诊断**：`CardRefreshDiag { at, result, reason, count }`（无 token / 地址）；设置页桌面卡片区显示「最近一次桌面卡片手动刷新：…」；导出操作日志头部同样输出。
- **测试**：87 单测 + 40 集成 = 127 全过（第十四轮 +7 单测、+2 集成）。
- **产物**：`OpenListSync-v0.2.2-test.hap`，1,764,300 bytes，sha256 `e5e59f9de1b9951bc43bc175cb97b4252fddaaa537c0143648842c4ee99fc653`，调试签名（verify-app success）。
- **未真机验**：卡片点击→FormExtensionAbility→HTTP→updateForm 时延、AssetStore 在卡片进程读 token、跨进程 preferences、失败态显示等。

## 第十三轮：桌面卡片右下角手动刷新按钮（0.2.1，覆盖自动刷新要求）

- **用户更正（最高优先级）**：不做自动后台刷新。已删除卡片的定时刷新：`form_config.json` → `updateEnabled: false` /
  `updateDuration: 0`（官方文档：updateDuration 单位 30 分钟，取 0 表示该参数不生效）；同时移除
  `ohos.permission.KEEP_BACKGROUND_RUNNING`，无 WorkScheduler / 无长时任务保活 / 无 setInterval。
- **只做右下角手动刷新按钮**（2x2 与 4x2 都有）：`postCardAction(this, { action: 'message', params: { molisyncCardEvent: 'refresh' } })`
  → `FormExtensionAbility.onFormEvent(formId, message)` → 只读 `listTasks('undone'|'done')` → 写 FormStore → `formProvider.updateForm`。
  message 事件只拉起 FormExtensionAbility，不拉起 UIAbility（不打开 App），更不会入队 / 调 `/api/fs/copy`（不触发运行）。
- **刷新中防连点**：状态落盘 `molisync_cardrefresh`（`refreshing` + startedAt）；下一次点击 `cardRefreshShouldSkip` 直接 return；
  按钮 `refreshDisabled='1'` → 「刷新中…」+ `.enabled(false)`；20 秒 stale 兜底不会永远卡死。
- **失败保留旧数据**：只写 `{ state:'failed', finishedAt }`，不动 `molisync_cardprog`；卡片右下方显示「更新失败 HH:mm」，
  左侧旧百分比 / 已完成 / 当前文件 / ETA 原样保留（不归零、不变空闲）；`updatedText` 仍为上次成功查询的「HH:MM 更新」。
- **卡片进程读配置与 token**：`FormStore.readRefreshSource` 读 preferences（`molisync_store` 的 servers/tasks/serverTasks/progressSnaps）；
  token 走 `SecretStore`（AssetStoreKit / HUKS，`molisync.openlist.token.<credentialId>`）→ 不进 preferences、不进日志、不上卡片。
  `OpenListClient` 新增可选超时参数，卡片进程用 3s 连接 / 4s 读（FormExtensionAbility 生命周期约 10 秒），undone+done 并发。
- **官方结论**（harmonyos_developer_knowledge MCP 查证）：
  - `postCardAction` 的 `message`：自定义消息，触发后调用提供方 `FormExtensionAbility` 的 `onFormEvent()`；`message` 未设
    `abilityName` 时默认拉起 FormExtensionAbility（`router` 才跳 UIAbility，`call` 会把 UIAbility 拉到后台）。
  - `FormExtensionAbility` 创建后 10 秒内无操作会被清理、不能常驻后台 → 只做短查询，不轮询。
  - 卡片进程可发 HTTP：官方「ArkTS 卡片图片更新」示例在 FormExtensionAbility 里下载网络图片并需 `ohos.permission.INTERNET`；
    FormExtensionAbility 受限模块清单只有 particleAbility / audio / camera / media / backgroundTaskManager（不含 NetworkKit / ArkData / AssetStoreKit）。
  - FormExtensionAbility 与主应用同一沙箱（`extensionability-overview`：是否有独立 Extension 沙箱 = 否），官方示例在
    FormExtensionAbility 里用 `preferences.getPreferences(context, ...)` 读写本地存储。
- **回归测试**：80 单测 + 38 集成（第十三轮新增 6 单测 + 2 集成；验收修复再 +2 单测）：右下角 2x2/4x2 都有刷新按钮、点击只发 message、不打开 App 不触发运行、
  刷新中防连点、失败保留旧数据标时间、token 不进日志/卡片、无自动定时刷新/后台轮询、刷新后左百分比/已完成/当前文件/ETA 与右侧行同步更新；
  验收修复：SettingsPage 无「30 分钟 / 定时兜底刷新」过时文案、刷新按钮热区 ≥40×32vp（2x2/2x4 几何不变）。
- **产物**：`OpenListSync-v0.2.1-test.hap`，1,719,387 bytes，sha256 `5e348f1df793a043790c505ff46f934673e8ae945cb4fd04bda05baa72d4fa49`，
  （验收修复后重签：**1,718,884 bytes，sha256 `be6f1031db709146eea911d166b2ee1a5aa53090c97786defa457edef085ac05`**）
  调试签名（`verify-app`：Find Hap Signing Block success v3 block 3 / profile type debug /
  verify codesign success / Digest verify result true SHA-256 / verify permission sign success / verify-app success）。
- **未真机验**：卡片按钮在真机的实际排版/点击、message→onFormEvent→HTTP→updateForm 的时延与 10 秒生命周期内完成度、
  AssetStoreKit 在 FormExtensionAbility 里读取 token、深色模式、刷新中禁用态等（全部仅静态 + 编译 + Node 测试）。
