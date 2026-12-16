# v2.1 可信版回滚手册

本批次三项改动均为「开关默认关闭 + 独立分支/提交」，回滚优先级：
**关开关（秒级，无数据风险） → revert 单个提交 → 执行 SQL down → 用全量 JSON 备份恢复**。

| 项 | 分支 | 开关（localStorage `finance_transport_dashboard_features`） | SQL 迁移 |
| --- | --- | --- | --- |
| 1 软删除 | `feat/v2.1-soft-delete` | `softDelete` | `supabase/migrations/20261215_v2.1_soft_delete.sql` / `_down.sql` |
| 1b 回收站（30 天） | `feat/v2.1-recycle-bin` | 跟随 `softDelete` | `supabase/migrations/20261215_v2.1_recycle_bin.sql` / `_down.sql` |
| 2 导入预检与快照回滚 | `feat/v2.1-import-precheck` | `importPrecheck` | 无（纯前端 + localStorage 快照） |
| 2b 导入默认合并 | `feat/v2.1-recycle-bin` | 默认开启；回滚开关 `legacyImportReplace`（默认关） | 无 |
| 3 周报真保存 | `feat/v2.1-weekly-save` | `weeklySave` | `supabase/migrations/20261215_v2.1_weekly_save.sql` / `_down.sql` |

> 开关入口：看板「🔌 后端」弹窗 →「v2.1 新路径开关」。默认全部关闭，关闭时走原有旧路径。
> 三项互不依赖，可单独回滚；`weeklySave` 与 `softDelete` 的 SQL down 互不影响。

## 0. 上线前必做：全量 JSON 备份

1. 打开看板，点「🔌 后端」→「🧯 数据安全」→「⬇ 全量 JSON 备份」；
2. 把下载的 `finance_transport_backup_<时间戳>.json` 存到仓库外（含 `projects`、`deleted` 墓碑与开关状态）；
3. 数据库侧另做一次 `pg_dump`（或 Supabase 快照），确保 RPC / 列变更可回退。

恢复方式：看板「📥 导入 Excel」选择该 JSON 文件（新路径按差异合并；若需完全覆盖，先关闭 `softDelete` / `importPrecheck` 走旧路径整表替换），或在浏览器控制台执行：

```js
const b = JSON.parse(/* 备份文件内容 */);
localStorage.setItem('finance_transport_dashboard', JSON.stringify(b.projects));
localStorage.setItem('finance_transport_dashboard_deleted', JSON.stringify(b.deleted || {}));
location.reload();
```

## 1. 软删除（提交 A）

**改动**：`projects.deleted_at/deleted_by/deleted_client` 三列 + `delete_project` RPC + 前端所有读取过滤（`filterDeleted`）+ 本地墓碑 `finance_transport_dashboard_deleted` + Excel 导入改差异合并/显式删除清单。

**Excel 删除清单用法**：在导出的台账里把要删项目的「项目状态」改成 `已删除`，该行保留「项目名称」（ID 可选），导入时按 ID 优先、名称兜底匹配；这些行不会作为项目写入，只进入删除清单。

**回滚步骤**

1. 关闭开关（推荐，秒级）：「🔌 后端」→ 取消勾选「软删除」→ 保存。前端恢复旧的物理移除逻辑，不再调用 `delete_project`；墓碑仍参与读取过滤，已删除项目不会复活。
2. 需要彻底回到旧代码：`git revert <提交A>`（不合并 main，只在特性分支回退）。
3. 需要回退数据库：在 Supabase SQL Editor 执行 `supabase/migrations/20261215_v2.1_soft_delete_down.sql`。
   - ⚠️ down 会删除 `deleted_at` 列，已软删除的行会重新出现在看板中；执行前先做全量 JSON 备份，并按需物理清理：
     ```sql
     -- 可选：物理清理软删除行（不可恢复，务必先备份）
     delete from public.projects where deleted_at is not null;
     ```
4. 回滚后清理本机墓碑（否则本机仍隐藏这些项目）：
   ```js
   localStorage.removeItem('finance_transport_dashboard_deleted');
   location.reload();
   ```

**验证**：删除一个测试项目 → 列表消失、刷新不复活 → 云端 `select id, deleted_at from projects where id='...'` 有值 → 关闭开关后旧路径仍可正常删除（仅本机移除）。

### 1b. 30 天回收站（提交 D）

**改动**：删除时把项目完整快照写入本地墓碑（`finance_transport_dashboard_deleted[id].project`），提供「🔌 后端 → 🧯 数据安全 → ♻ 回收站」：列出剩余天数、恢复、清理到期项；`restore_project` / `purge_deleted_projects` RPC 负责云端恢复与 30 天物理清理。统计卡、阶段条、问题汇总、看板与导出台账全部基于 `projects`，删除项已在读取层过滤。删除确认文案写明「进入回收站 30 天、可恢复、统计/阶段条/问题汇总/导出均不再包含」。

**回滚步骤**

1. 关 `softDelete` 开关：删除回到「仅本机移除」，回收站入口不再有新增数据（历史墓碑仍参与过滤）。
2. 代码级回退：`git revert <提交D>`；如仍需保留导入默认合并，单独 revert 该部分或改回旧整表替换开关。
3. 数据库回退：执行 `supabase/migrations/20261215_v2.1_recycle_bin_down.sql`（只删两个 RPC，不动 `deleted_at`）。
4. 彻底放弃回收站：先全量 JSON 备份，再按需清理本机墓碑：
   ```js
   localStorage.removeItem('finance_transport_dashboard_deleted');
   location.reload();
   ```

**验证**：删除后回收站显示项目与剩余天数 → 恢复后回到看板且统计/阶段条/问题汇总/导出一致 → 将墓碑 `at` 改为 40 天前后刷新，本机与云端到期项被清理。

> 注意：`purge_deleted_projects` 会物理删除超期行，属不可恢复操作；无编辑口令时前后端都不会调用。

### 1c. 导入默认「缺失项保留」（提交 D）

**改动**：Excel/JSON 导入默认走差异合并——表中未出现的本机项目保留，只有状态列写「已删除」的行（显式删除清单）才会删除；行级勾选删除按任务书后置，本批不做。旧整表替换保留为回滚开关 `legacyImportReplace`（默认关闭）。

**回滚步骤**：仅需开启 `legacyImportReplace` 开关即可恢复旧整表替换；或 `git revert <提交D>` 中导入部分。开关关闭时不会删除任何未在删除清单中的项目。

**验证**：导入只含 1 个项目的表 → 其余本机项目保留；加入一行状态「已删除」→ 仅该项目进回收站；开启 `legacyImportReplace` → 回到整表替换。

## 2. Excel 导入预检与快照回滚（提交 B）

**改动**：`importPrecheck` 开关开启后，导入改为「解析 → 校验（必需列）→ 差异预览（新增/更新/冲突/删除/无变化）→ 确认执行」；执行前把当前 `projects` 与删除墓碑写入本机快照 `finance_transport_dashboard_import_snapshot`，可在「🔌 后端 → 🧯 数据安全 → ↩ 回滚上次导入快照」一键恢复。写操作统一走 `requireWrite`，只读模式无法打开预检。删除项进入回收站（见 1b），可按项目恢复。

**回滚步骤**

1. 关开关（推荐）：「🔌 后端」→ 取消勾选「Excel 导入预检」→ 导入回到旧路径（`softDelete` 关闭时整表替换，开启时差异合并）。
2. 只撤销某次导入：点「↩ 回滚上次导入快照」→「回滚到该快照」。快照只在本机，回滚后如需同步云端，请用导出 Excel 核对后手工补录或重新导入。
3. 代码级回退：`git revert <提交B>`；快照键随之失效，可手动清理：
   ```js
   localStorage.removeItem('finance_transport_dashboard_import_snapshot');
   ```
4. 浏览器存储配额不足时，预检会**拒绝执行导入**并提示快照写入失败——这是有意设计（没有快照不导入）。

**验证**：构造含新增/更新/冲突/删除行的文件 → 预检计数与明细正确 → 确认后仅应用非冲突项，问题闭环与周报不丢 → 刷新仍为导入结果 → 一键回滚后恢复导入前状态、快照清除。

## 3. 周报真保存（提交 C）

**改动**：`weeklySave` 开关开启后，`saveWeeklyProgress` 改为 `await save_weekly` 成功才提示成功；失败时记录 `synced=false`、保存指示器显示「周报未同步」、详情历史行标「未同步」、右下角常驻带「重试」按钮的失败提示；下次加载 / 重新连接云端时 `flushPendingWeekly` 自动补推。加载链路改为按 `updated_at` 合并周报（云端旧记录不会整段覆盖本机新记录）。数据库侧 `weekly_progress` 增加 `updated_at` + 触发器 + 索引。

**回滚步骤**

1. 关开关（推荐）：「🔌 后端」→ 取消勾选「周报真保存」→ 回到「先提示成功、云端异步补写」的旧路径；已存在的数据不受影响（`synced`/`updatedAt` 只是附加字段）。
2. 代码级回退：`git revert <提交C>`。
3. 数据库回退：执行 `supabase/migrations/20261215_v2.1_weekly_save_down.sql`。
   - down 会删除 `updated_at`，前端退化为「按 weekKey 后写优先」合并；历史周报不丢。
4. 若需要清理本机未同步标记（可选）：
   ```js
   // 关闭开关后，把 synced=false 的记录标记为已同步，避免反复补推提示
   const k = 'finance_transport_dashboard';
   const list = JSON.parse(localStorage.getItem(k) || '[]');
   list.forEach(p => Object.keys(p.stages || {}).forEach(sk => (p.stages[sk].weeklyProgress || []).forEach(r => { r.synced = true; })));
   localStorage.setItem(k, JSON.stringify(list));
   location.reload();
   ```

**验证**：断开/模拟云端失败保存周报 → 提示失败且带重试、指示器「周报未同步」；恢复后点重试 → 成功且 `synced=true`；构造云端旧记录与本机新记录 → 加载后保留本机较新一条、云端独有周次补入；旧路径（开关关闭）仍立即提示并异步补写。

## 4. 本批次回滚演练与自测结论

| 演练项 | 方式 | 结果 |
| --- | --- | --- |
| 开关回滚 | 四项开关逐个关闭后跑旧路径用例 | 通过：整表替换（legacyImportReplace）、本机物理移除、先提示后异步补写均可用 |
| 提交回滚（批次一~三） | 临时分支 `tmp/rollback-drill` 依次 `git revert` C→B→A，每次做语法校验 | 通过：三次 revert 均无冲突、`node --check` 通过；全部回滚后与批次前完全一致 |
| 提交回滚（A 批收口） | 临时分支 `tmp/v2.1-a-rollback` `git revert` D，语法校验 + 与合并前 diff | 通过：无冲突、语法通过、`git diff 8701ae7` 为空（回到批次一~三状态） |
| 集成合并 | `integration/v2.1` 合并 hotfix + 三个特性分支 + 收口分支 | 无冲突；每次合并均为独立提交，可按合并提交逐个回退 |
| SQL down | 脚本审阅 + 事务边界检查（无生产库访问权限，未实际执行） | 待 DBA 在预发库执行验证 |
| 快照回滚 | 导入预检确认后点「回滚上次导入快照」 | 通过：项目/问题/周报/墓碑恢复到导入前 |
| 回收站恢复 | 删除 → 回收站恢复 → 统计/阶段条/问题汇总/导出复核 | 通过：恢复后各处数字一致 |
| 删除不复活 | 删除后刷新、重新加载云端数据 | 通过：墓碑 + deleted_at 双重过滤 |

## 5. 合并到 main 的建议顺序

1. 先合 `fix/v2.1-trust-hotfix`（P0 止血，独立于开关）。
2. 再合 `feat/v2.1-soft-delete`（含迁移，需 DBA 先跑预发）。
3. 接着 `feat/v2.1-import-precheck`。
4. 然后 `feat/v2.1-weekly-save`（含迁移）。
5. 最后 `feat/v2.1-recycle-bin`（A 批收口，含迁移；依赖第 2 步的 `deleted_at`）。
6. 每步合并后跑一次回归；回收站 RPC 迁移必须在开关 `softDelete` 打开前执行。
7. 全部合并后保持三个开关默认关闭，按「软删除 → 导入预检 → 周报真保存」灰度开启，每次开启前做全量 JSON 备份。

> 遗留：`delete_project` 依赖库内 `edit_code_ok(p_code)` 函数（与 `save_project` 同源），需后端交付经理确认函数签名与授权；本批次无法真连生产库，RPC 与触发器仅做脚本级审阅。
>
> 另：软删除行仍可被匿名 `select` 读到（RLS 未按 `deleted_at` 过滤），前端只是不展示；若删除涉及敏感数据下架，需要后端补 RLS 或视图层过滤。
>
> 回收站定时清理依赖前端加载/连接时触发，若长期无人打开看板，云端超期行不会被自动清；如需强保证，可在数据库侧加 pg_cron 定时调用 `purge_deleted_projects`（需另行授权）。

## 6. v2.2 权限层（分支 `feat/v2.2-permissions`）

| 项 | 开关 | SQL 迁移 |
| --- | --- | --- |
| L1/L3/L4 三档能力 + token 写 RPC | `capabilityLayer`（默认关） | `supabase/migrations/20261216_v2.2_permissions.sql` / `_down.sql` |
| 硬锁（可选，灰度后再上） | 跟随 `capabilityLayer` | `supabase/migrations/20261216_v2.2_hard_lock.sql` / `_down.sql` |

**回滚步骤**

1. 关开关（推荐，秒级）：「🔌 后端 → v2.1 新路径开关 → v2.2 权限层」取消勾选；前端立即回到 v2.1「有口令即可写」，所有按钮恢复旧可见性。
2. 服务端退场：执行 `20261216_v2.2_permissions_down.sql`；开关仍开时前端会自动回退 `edit_code_ok`（兼容模式，L3，无 token）。
3. 已执行 hard_lock 的，先执行 `20261216_v2.2_hard_lock_down.sql` 恢复匿名读基表，否则旧路径读不到 `projects`。
4. 代码级回退：`git revert <v2.2 提交>`。
5. 清理本机登录态（可选）：
   ```js
   sessionStorage.removeItem('finance_transport_auth');
   location.reload();
   ```

**验证**：L1 看不到导出/导入/删除/变更日志/后端配置；L3 只能看到本人负责的项目、无 Excel 导出、能编辑但删除提示无权；L4 删除落墓碑、变更日志可读、可见全部项目并提示补负责人；过期 token 提示重新登录；关开关后旧口令路径可正常读写。

> 详见 `docs/permissions-v2.2.md`（能力矩阵、实现位置、自测结论、剩余风险）。
