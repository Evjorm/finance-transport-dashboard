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

_本批次后续提交补充。_

## 3. 周报真保存（提交 C）

_本批次后续提交补充。_
