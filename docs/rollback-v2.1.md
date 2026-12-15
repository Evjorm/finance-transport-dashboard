# v2.1 可信版回滚手册

本批次三项改动均为「开关默认关闭 + 独立分支/提交」，回滚优先级：
**关开关（秒级，无数据风险） → revert 单个提交 → 执行 SQL down → 用全量 JSON 备份恢复**。

| 项 | 分支 | 开关（localStorage `finance_transport_dashboard_features`） | SQL 迁移 |
| --- | --- | --- | --- |
| 1 软删除 | `feat/v2.1-soft-delete` | `softDelete` | `supabase/migrations/20261215_v2.1_soft_delete.sql` / `_down.sql` |
| 2 导入预检与快照回滚 | `feat/v2.1-import-precheck` | `importPrecheck` | 无（纯前端 + localStorage 快照） |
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

## 2. Excel 导入预检与快照回滚（提交 B）

**改动**：`importPrecheck` 开关开启后，导入改为「解析 → 校验（必需列）→ 差异预览（新增/更新/冲突/删除/无变化）→ 确认执行」；执行前把当前 `projects` 与删除墓碑写入本机快照 `finance_transport_dashboard_import_snapshot`，可在「🔌 后端 → 🧯 数据安全 → ↩ 回滚上次导入快照」一键恢复。写操作统一走 `requireWrite`，只读模式无法打开预检。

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

_本批次后续提交补充。_
