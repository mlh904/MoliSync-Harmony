# OpenList API 笔记（核对来源 + 本轮实现约定）

> 核对方式：web_search / 官方文档与 OpenList（AList 系）源码约定；没有真实 OpenList 服务器可测，
> 全部 HTTP 行为以 `tests/mock-openlist.cjs` 模拟并用集成测试覆盖。

## 鉴权

- 请求头：`Authorization: <token>`（原值，**不要**加 `Bearer`；OpenList 文档有明确提示）。
- 响应信封：`{ code: number, message: string, data: ... }`；`code === 200` 为成功。
  401 表示 Token 无效；HTTP 401 与 `code: 401` 都按 auth 失败处理。

## 文件接口（POST，JSON body）

| 接口 | body | data |
| --- | --- | --- |
| `/api/fs/list` | `{ path, password, page, per_page, refresh }` | `{ content:[{name,size,is_dir,modified,created,provider,type}], total, write, provider }` |
| `/api/fs/get` | `{ path }` | 单条 FsEntry |
| `/api/fs/mkdir` | `{ path }` | null |
| `/api/fs/copy` | `{ src_dir, dst_dir, names:[], overwrite, skip_existing, merge }` | `{ tasks:[TaskInfo] }`（有的版本可能是 null / 数组 / 单个） |
| `/api/fs/remove` | `{ dir, names:[] }` | null |

`/api/fs/copy` 的 `overwrite` 是整批参数：`buildCopyBatches` 里只要批内有任意 `overwrite` 项就把整批 `overwrite=true`
（`skip_existing` 传 false）。`names` 只放文件名（不带目录），`src_dir`、`dst_dir` 是绝对目录。

## 复制任务接口

- 新路径：`GET /api/task/copy/undone`、`GET /api/task/copy/done`（返回 `data` 为裸数组，也容错 `{list:[...]}` / `{tasks:[...]}`）。
- 单任务：`POST /api/task/copy/info?tid=...`、`POST /api/task/copy/cancel?tid=...`、`POST /api/task/copy/retry?tid=...`。
- 批量取消：`POST /api/task/copy/cancel_some`，body 为 id 数组。
- 旧版/别名：`/api/admin/task/copy/...`。客户端先试新路径，**404 / not found 时自动回退**旧路径并把结果缓存到 `taskPrefix`。
- `TaskInfo` 字段（容错读取）：`id, name, state, status, progress, total_bytes, error`。
  `state` 可能是字符串（pending/running/succeeded/errored/canceled/canceling）或数字（0..5），`normalizeTaskState` 做了映射。
  `progress` 缺省时从 `status` 的 `"37%"` 解析。任务名形如 `copy [Local](/src/a.mp4) to [Local](/dst)`，
  客户端在 `tasks` 数量对不上 `names` 数量时用任务名匹配（`matchRelByTaskName`）。
- 提交后拿不到任务 id 时：先 `undone` 列表按名字匹配；还找不到就等一次 `pollMs` 后**直接列目标目录校验大小**（`verifyBatch`）。

## 已知版本差异 / 容错

- 有些 OpenList 版本 `/api/fs/copy` 返回 `data: null`（不返还任务）→ `verifyBatch` 回退校验，日志明确写「服务器未返回任务信息，已直接校验目标」。
- 任务接口的 `undone/done` 可能返回数组或 `{ list }`，`parseTaskInfo` 字段缺失不崩溃（`JsonNode` 每次读都有 fallback）。
- 分页：`listDir(path, page, perPage=200)`；`listDirAll` 循环到 `all.length >= total` 或空页。
- `list_dir` 空目录可能 `content: null`：`parseFsList` 把它当空数组。

## 第六轮核对补遗（任务状态 / 取消 / refresh）

- 任务状态枚举（OpenListTeam/tache `state.go`，**数字**）：`0 pending / 1 running / 2 succeeded / 3 canceling /
  4 canceled / 5 errored / 6 failing / 7 failed / 8 waiting_retry / 9 before_retry`；老版本为字符串。
  `normalizeTaskState()` 两种都认（`canceling`→`canceling` 等）。`describeTaskStatus()` 只用于 UI 的中文可读文案，
  原始 `state/status/progress` 照抄进「原始日志」。
- 复制状态原文（`internal/fs/copy_move.go`）：`getting src object`、`src object is dir, listing objs`、
  `src object is dir, added all ... tasks of objs`、`getting src object link`、`uploading`。
- 取消：`POST /api/task/copy/cancel?tid=<id>`（query 里 tid，无 body）；批量 `POST /api/task/copy/cancel_some`
  body 为 id 数组；旧路径 `/api/admin/task/copy/cancel?tid=`（404 自动回退）。`cancelTask()` 把 404/not found 当成功
  （任务已结束）。暂停/停止时对每个在途 tid 逐个调 cancel；失败不假装已停，条目 reason 写「服务器端仍在传输（取消请求失败：…）」。
- `/api/fs/list` 的 `refresh: true` 是官方绕过目录缓存的开关：运行前强制刷新、提交前逐批复查、浏览页/选文件夹强制刷新都传它。
- 轮询：每轮读 `undone` + `done` 取真实 state/progress；`total_bytes` 无值时以「已完成文件大小 / 耗时」估速度并标
  `speedEstimated=true`（UI 显示「（估算）」）；状态停在 `getting src object*` 超过 `linkTimeoutMs`（默认 60s）→ 取消并记失败
  「获取源文件链接超时…」。
- 提交前目标复查发现已存在且大小一致 → skipped（「提交前复查」）；`/api/fs/copy` 返回「已存在 / exists」类错误 → skipped 而非 failed。
- 状态计数 5 个互斥桶：等待中 / 进行中 / 成功 / 失败（含已取消）/ 跳过；跳过不再重复算「其他」。
  总数 = 等待 + 进行中 + 成功 + 失败 + 跳过。

## 第七轮核对补遗（监控型架构：重开读服务器进度）

> 核对方式：web_search 查阅 OpenList 官方文档（openlist.apifox.cn 的「获取已完成 / 未完成任务」）+ OpenListTeam 源码约定。
> 没有真实 OpenList 服务器；HTTP 行为用 `tests/mock-openlist.cjs` 集成测试模拟。

- 两个队列（`GET`，无 body）：`GET /api/task/copy/undone`（pending / running / canceling）、`GET /api/task/copy/done`
  （succeeded / errored / canceled）。响应 `data` 官方是**裸数组**；本项目 `listTasks()` 额外容错 `{list:[...]}`、
  `{tasks:[...]}` 与 `null`（不同版本 / 包装层）。
- 任务字段（官方文档与实测笔记一致）：`id, name, creator, creator_role, state, status, progress, start_time, end_time,
  total_bytes, error`。`TaskInfo` 新增 `startTime`（读 `start_time` 原文），重开时用来估「已用时间 → 估算速度」。
- 任务名单：`copy [驱动挂载点](源绝对路径) to [驱动挂载点](目标目录绝对路径)`，例：`copy [Local](/src/a.mp4) to [Local](/dst)`。
  `parseCopyTaskName()` 用容错正则解析（带方括号官方形态 + 旧版 `copy src to dst` 纯文本形态），
  再按「源路径落在同步任务的 sourcePath 下、目标落在 targetPath 下」找回相对路径（`relPathForTask`）。
- 单任务查询 `POST /api/task/copy/info?tid=`（GET 同一 URL 会返回 SPA 的 index.html，不能当 JSON）；
  本客户端 `taskInfo()` 本来就用 POST。
- **队列不持久化**：OpenList 重启后 `undone` / `done` 里可能查不到之前提交的任务（官方默认 `persist_data=[]`）。
  所以「按任务 ID + 源/目标路径都找不到」时，只能如实显示「服务器无此任务」（`serverMissing=true`），
  本地最后一份快照只做带标注的占位，不假装服务器还有这个任务。
- 本轮本地只保存：同步任务配置、服务器连接（Token 仍在 HUKS/Asset Store）、
  **服务器任务 ID 映射**（`serverTasks`: tid / taskId / relPath / size / srcPath / dstPath / submittedAt）与
  **最近进度快照**（`progressSnaps`，裁成摘要：items ≤120、logs ≤30）。进度以服务器查询为准，快照只是打开占位。
- 提交拿到 `TaskInfo.id` 后立刻回调 `onBindings` → `AppStore.addServerBindings()` → `preferences.put` + `flush`，
  早于轮询；App 随即被杀也能在下次打开时按这些 tid 找回（`undone`/`done` 里仍在的话）。

## 第十轮核对补遗（一次性批量下发 names[] + 服务器排队）

- `POST /api/fs/copy` body：`{ src_dir, dst_dir, names: [...], overwrite? }` —— 一次可以把同一源目录下的多个文件名交给服务器，
  服务器为每个名字生成一条 copy 任务并自己排队（受 OpenList 自己的并发/队列设置控制，**不受手机端控制**）。
  本轮：按「源目录 → 目标目录」分组，`COPY_CHUNK_SIZE = 100` 分片；同一运行动作里**所有批次都提交完**才算下发完成。
  返回值是任务数组（可能每批多条），拿到 `id` 就立刻落盘 `ServerTaskBinding`（tid ↔ 相对路径）。
- 服务器返回「已存在 / exists」类错误时：从报错文本里 `[名字]` / 目标目录列目录确认同大小文件 → 该文件按已存在跳过，
  其余文件重试（1..5 轮）；仍失败才标 `failed` + 「下发失败：…」，**不整批回滚**。
- `state === pending` = 服务器已收下但未开始（UI「等待」）；running/copying = 进行中；succeeded = 成功；errored/canceled = 失败/已取消。
  排队语义：`serverLimit`（mock 用）模拟服务器并发限制时，超出并发的新任务保持 pending，直到前面的完成。
- 删除手机端逐个提交的 worker（并发 1 的 `submitBatch/batchWorker/runBatches`）：手机不再控制提交节奏，并发由 OpenList 设置决定。
