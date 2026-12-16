# v2.2 最小权限体系（L1 只读 / L3 岗位编辑 / L4 管理员）

> 分支：`feat/v2.2-permissions`（从 `integration/v2.1` @ 9904a89 切出）
> 范围：不做 L0/L2、不做具名账号、不做读审计；全部新路径由开关 `capabilityLayer` 控制，**默认关闭**。

## 1. 能力矩阵（前端 `can(action)`，服务端 RPC 再校验）

| 动作 | L1 只读 | L3 岗位编辑 | L4 管理员 |
| --- | --- | --- | --- |
| view / print（打印、另存 PDF） | ✅ | ✅ | ✅ |
| export（Excel / 全量 JSON / 问题汇总导出） | ❌ | ❌（试点期仅打印/PDF） | ✅ |
| editProject / saveIssue / saveWeekly | ❌ | ✅ | ✅ |
| delete / restore / purge | ❌ | ❌ | ✅ |
| import（含导入快照回滚） | ❌ | ❌ | ✅ |
| password（维护 L3/L4 口令） | ❌ | ❌ | ✅ |
| backendConfig（AnonKey/连接配置、数据安全面板） | ❌ | ❌ | ✅ |
| changeLog | ❌ | ❌ | ✅（只经 `l4_change_log`） |

- L1 无口令：可看全部项目、金额、客户全称；只给打印/PDF。
- L3 用编辑口令：只看/只写本人负责的项目（见 1.1），不提供 Excel/全量导出，看不到删除、导入、口令、变更日志；每次写都落 `change_log`。
- L4 用独立管理口令：删除/恢复/导入/口令/导出/变更日志全开，可见全部项目。
- 不做具名账号：`actor` 仍是「记录人姓名」，L4 在变更日志里可见。

### 1.1 L3 可见范围（试点期）

- 归属判定：项目 `accountManager`（客户经理）或 `industryDirector`（行业总监）任一与当前登录 `actor`（记录人姓名）一致，即视为本人负责；比较前去掉空格、忽略大小写。
- `accountManager` 与 `industryDirector` 都为空 → L3 不可见；L4 可见，并在统计卡下方显示「⚠ 有 N 个项目未填负责人」提示补录。
- 作用范围：看板项目卡、统计卡与统计明细、阶段条、提醒、问题汇总、导出台账（L4）、项目详情与编辑入口；L3 打开他人项目详情会被拦并提示。
- `actor` 为「未署名」或为空时，L3 不匹配任何项目（等价全不可见）。
- 服务端归属校验不做，留 v2.2.1；本批只是前端可见性收敛，接口仍按 tier 校验。

## 2. 前端实现（单文件 `index.html`）

| 位置 | 内容 |
| --- | --- |
| 顶栏 | 版本号 v2.2；新增 `🔑 身份`（`authBtn` / `authBadge`）与 `🖨 打印/PDF`（`printBtn`） |
| 判定层 | `CAP_ACTIONS` + `authTier()` + `can(action)` + `requireCap(action,label)`；旧 `requireWrite` 保留为 `requireCap('editProject', …)` 的别名 |
| 登录态 | `sessionStorage.finance_transport_auth = {tier, token, expiresAt, legacy}`；8 小时有效，过期即 L1 |
| 登录流程 | `submitAuth()` → `verify_code(p_code,p_actor,p_client)`；失败限流由服务端返回；RPC 未部署时自动回退 `edit_code_ok`（`legacy:true`，L3，无 token） |
| 口令维护 | `changeAuthCode()` → `l4_set_code(p_which,p_new_code,p_token)`，只提交明文到 RPC，不写代码/日志 |
| 写路由 | `capRpc(legacyName, tokenName, legacyArgs, tokenArgs)`：有 token 走 `l3_*`/`l4_*`，否则走 v2.1 的 `p_code` 接口；新 RPC 缺失时一次性回退旧接口 |
| 读取 | 图层开启时读 `projects_public` / `weekly_progress_public`（过滤 `deleted_at`），视图缺失自动回退基表 |
| 按钮规范 | `applyCapabilities()` 统一控制：无权限即隐藏（`display:none`），写入口另有 `requireCap` 兜底 |
| L3 可见范围 | `canSeeProject()` / `visibleProjects()`：客户经理或行业总监匹配 `actor`；两项为空不可见；看板、统计、阶段条、提醒、问题汇总、详情、导出统一取数；L4 用 `ownerHint` 提示补负责人 |
| 审计 | L3 每次写都经 `l3_*` RPC 带 `p_token`（服务端解析 actor/tier），SQL 内 `app_log` 统一写 `change_log(project_id, op, actor, actor_tier, detail)` |
| 离线 | `authTier()` 在 `sbEnabled()===false` 时固定 L1，身份徽标显示「· 离线」，首屏 toast 显式提示 |

数据层路由点：`sbUpsertProject`→`l3_save_project`、`sbPatchProject`→`l3_patch_project`、`sbSaveIssue`→`l3_save_issue`、`pushIssue`→`l3_patch_issue`、`sbUpsertWeekly`→`l3_save_weekly`、`sbDeleteProject`→`l4_delete_project`、`sbRestoreProject`→`l4_restore_project`、`purgeExpiredRemote`→`l4_purge_deleted`、导入→`l4_import_projects`、变更日志→`l4_change_log`。

## 3. 迁移脚本（未执行生产库）

| 文件 | 作用 | 回滚 |
| --- | --- | --- |
| `supabase/migrations/20261216_v2.2_permissions.sql` | `pgcrypto`；`app_config` / `app_session` / `app_auth_attempt`；`verify_code`、`app_check_token`、`app_token_actor`、`app_log`、`app_upsert_project`；`l3_*` / `l4_*` RPC；`projects_public` / `weekly_progress_public` 视图；`change_log.actor_tier` | `20261216_v2.2_permissions_down.sql` |
| `supabase/migrations/20261216_v2.2_hard_lock.sql`（可选，灰度后再上） | revoke anon 写基表；select 改走视图；`change_log` 禁止匿名直读 | `20261216_v2.2_hard_lock_down.sql` |

要点：
- 口令只存 bcrypt 哈希（`crypt(code, gen_salt('bf',12))`）；迁移与代码里没有任何真实口令，seed 示例在迁移文件末尾注释里，由 L4 在 SQL Editor 手工执行。
- token 32 字节随机，`sha256` 哈希存 `app_session`，8 小时过期；`l4_purge_deleted` 等 RPC 用 `app_check_token(p_token,'L4')` 拒绝越权。
- 限流 5 次/15 分钟，按 `p_client` 计数；`verify_code` 用返回 `{ok:false,error}` 而非抛异常，保证失败计数能落库。
- 兼容期：`edit_code_ok` 保留；未配置 `admin_code_hash` 时 `verify_code` 可用旧口令识别 L3。

## 4. 自测（离线 harness + 模拟 Supabase，全部通过）

方法：生成 `index.html` 的离线副本（去掉外网 CDN），在 head 注入 localStorage 场景与 `_sb` mock（记录 RPC 名与入参），iframe 逐场景执行后汇总。共 10 个场景 62 条断言，`DONE pass=62 fail=0`。

| 场景 | 覆盖点 | 结果 |
| --- | --- | --- |
| legacy | 开关关闭：`can(editProject/export/delete)` 与 v2.1 等价；不做可见范围过滤；写走 `save_project`；身份/打印按钮隐藏 | 7/7 |
| L1 | 只读：view/print 通过，export/edit/delete/import/changeLog/backendConfig 拒绝；可见全部项目；按钮隐藏；弹窗被拦 | 7/7 |
| L3 | 只给打印/PDF、Excel 导出入口全部隐藏；可见范围=客户经理/行业总监匹配（4 个项目只见 2 个）；看板/统计/阶段条/问题汇总同步收敛；他人详情被拦；写走 `l3_*` 带 token；问题/周报写入审计断言；删除被拦；服务端 42501 返回 false；清空负责人后提示将不可见 | 21/21 |
| L4 | 可见全部项目；台账与问题导出入口可见；未填负责人提示可见（1 个项目）；可打开任意项目详情 | 5/5 |
| expired | 过期 token 降为 L1，提示「登录已过期」 | 2/2 |
| ratelimit | `verify_code` 返回限流错误：不签发凭证、提示可见、仍无导出权限 | 3/3 |
| login | `verify_code` 成功：L4 全开、按钮全开、actor 落库 | 4/4 |
| l4ops | 删除走 `l4_delete_project` 带 token、落墓碑；变更日志走 `l4_change_log`、不直查表 | 4/4 |
| filter | 读 `projects_public`；`deleted_at` 行与本机墓碑均被过滤；周报读视图 | 4/4 |
| offline | 离线固定 L1，身份徽标显示离线，首屏提示，浏览/打印仍可用 | 5/5 |

另：
- `node --check` 通过（内联脚本）；迁移脚本用 libpg_query（pglast）校验外层 SQL 与 18 个 PL/pgSQL 函数体语法，均通过。
- 审计静态断言：5 个 `l3_*` 写函数均经 `app_log` 留痕；`app_log` 写入 `project_id/op/actor/actor_tier/detail`；6 个 L4 RPC 均校验 `tier=L4`。

## 5. 回滚

优先级：**关开关 → revert 提交 → 执行 SQL down → 全量 JSON 备份恢复**。

1. 关开关（秒级）：「🔌 后端 → v2.1 新路径开关 → v2.2 权限层」取消勾选。前端立即回到 v2.1「有口令即可写」旧路径，`can()` 对读类动作全放行、写类动作等价 `canWrite()`。
2. 保留开关但撤掉服务端：执行 `20261216_v2.2_permissions_down.sql`；前端 `verify_code` 缺失时自动回退 `edit_code_ok`（兼容模式，L3，无 token），写请求走旧 `p_code` 接口。
3. 代码级回退：`git revert <v2.2 提交>`（不合并 main，只在特性分支回退）。
4. 若已执行 hard_lock：先执行 `20261216_v2.2_hard_lock_down.sql` 恢复匿名读基表，再考虑 1/2；否则旧路径读不到 `projects`。
5. 本机登录态清理（可选）：
   ```js
   sessionStorage.removeItem('finance_transport_auth');
   location.reload();
   ```

## 6. 剩余风险 / 遗留

- **SQL 未连库**：迁移只做脚本级审阅与语法解析，未在预发/生产执行；`change_log` 列名（`project_id/project_name/table_name/op/actor/client/detail`）与 `weekly_progress` 唯一键 `(project_id, stage_key, week_key)` 需 DBA 对照实际库确认。
- **hard_lock 未执行**：当前匿名仍可直读基表（含已软删除行），安全边界靠前端 + RPC；需要彻底收口时按灰度执行 hard_lock。
- **L3 归属仅前端**：`canSeeProject()` 只收敛前端可见性与入口，`l3_*` RPC 仍允许写任意项目；服务端按项目负责人校验留 v2.2.1。`actor` 自填，冒用他人姓名可越界，试点期靠管理约定。
- **同名/别名字段**：可见范围只认「客户经理」「行业总监」两个文本字段，姓名写法不一致（全半角、别名）会匹配失败；需在台账侧统一写法。
- **未填负责人**：这类项目 L3 完全不可见（试点期规则），L4 有常驻提示；上线前建议先补齐历史项目负责人。
- **无 token 的兼容模式**：`verify_code` 未部署或旧口令回退时，写请求仍是 `p_code`，等级只在前端体现；服务端仍是「口令正确即可写」。
- **限流粒度**：按 `p_client`（localStorage 生成）计数，清空存储可绕过；如需强限流应加 IP/服务端维度。
- **浅克隆**：仓库内仅保留 `main` 与 `integration/v2.1` 聚合提交，历史特性分支引用不可用，回滚以本分支提交为单位。
