# v2.2 预发核验收尾记录

> 日期：2026-12-18 ｜ 环境：`dvkuppytthuaankknzbu`（预发）｜ 结论：**通过（允许试点，附带已知风险）**
> 关联：[核验 SQL](post-change-verify.sql) ｜ [DBA 执行单](dba-preprod-runbook.md) ｜ [试点手册](pilot-enable-runbook.md) ｜ [生产决策](production-change-decision.md)

## 1. 核验结果

| # | 项目 | 期望 | 实际 | 结论 |
| --- | --- | --- | --- | --- |
| 1 | 迁移对象-表/视图 | 5/5 | 5/5 | 通过 |
| 2 | 迁移对象-关键函数 | 13/13 | 13/13（public 下共 18 个函数） | 通过 |
| 3 | `e2e_%` 残留（projects / weekly_progress / change_log） | 0 / 0 / 0 | 0 / 0 / 0 | 通过 |
| 4 | 最近 50 条审计疑似测试记录 | 0 | 0 | 通过 |
| 5 | 数据量 projects | 基线内 | 10 | 通过 |
| 6 | 数据量 weekly_progress | 基线内 | 14 | 通过 |
| 7 | 数据量 change_log | 基线内 | 42 | 通过 |
| 8 | `projects.deleted_at` 非空 | 与删除记录一致 | 0 | 通过 |
| 9 | `weekly_progress` 重复键组 | 0 | 0 | 通过 |
| 10 | 口令配置 `edit_code_hash` / `admin_code_hash` | 均存在 | 均存在 | 通过 |
| 11 | `hard_lock` | 未执行（本窗口预期） | 未执行 | 符合预期 |
| 12 | `anon` 对基表 `projects`/`weekly_progress`/`change_log` 的 INSERT/UPDATE/DELETE | 应为 false | **仍开放（true）** | **已知风险，需后续 hard_lock 收口** |

**综合**：迁移对象、数据面、审计面、口令配置全部通过，无测试数据残留；唯一未收口项是匿名直写基表仍开放，属计划内（`hard_lock` 本窗口不执行）。

## 2. 证据缺口（本次未覆盖）

| 项 | 缺口 | 影响 | 补证方式（只读） |
| --- | --- | --- | --- |
| 第 1 项（对象存在） | 未直接查询 `information_schema.tables/columns`，使用 `to_regclass`/`pg_proc` 判断 | 不能排除「同名对象但列不一致」 | `select table_name from information_schema.tables where table_schema='public' and table_name in ('app_config','app_session','app_auth_attempt','projects_public','weekly_progress_public');`；并核对 `app_session`/`app_auth_attempt` 列 |
| 第 4 项（权限） | 未直接查询 `information_schema.role_table_grants` / `role_routine_grants`，使用 `has_table_privilege`/`has_function_privilege` | 权限继承/角色成员关系可能未体现到最终有效权限的细节 | ```sql
select grantee, table_name, privilege_type from information_schema.role_table_grants
 where table_schema='public' and table_name in ('projects','weekly_progress','change_log') order by 1,2,3;
select grantee, routine_name, privilege_type from information_schema.role_routine_grants
 where routine_schema='public' order by 1,2,3;
``` |
| 第 6 项（口令 key） | 未直接查询 `information_schema.columns` 确认 `app_config.key/value` 结构，使用业务表 left join 判断 | 若表结构被改动，key 存在性判断可能失真 | `select column_name, data_type from information_schema.columns where table_schema='public' and table_name='app_config' order by ordinal_position;` |

> 缺口不改变本次「通过」结论，但建议在下一次变更窗口（hard_lock 前）用上述只读 SQL 补齐并存档。

## 3. 已知风险与后续动作

| 风险 | 说明 | 后续 |
| --- | --- | --- |
| 匿名直写基表 | `anon` 对 `projects`/`weekly_progress`/`change_log` 的写权限仍开放；前端 L1/L3/L4 限制只是界面约束，知道 AnonKey 的人可绕过 RPC 直写 | 试点稳定后执行 `20261216_v2.2_hard_lock.sql`（独立窗口，先备份） |
| 直写绕过审计 | 直写不会经过 `app_log`，`change_log` 可能缺记录 | hard_lock 后自然收口；试点期不对外公开 AnonKey/接口 |
| 归属仅前端 | L3 可见范围按 `actor` 匹配负责人，服务端未校验归属 | 留 v2.2.1；试点期靠管理约定 |
| 证据缺口 | 第 1/4/6 项未直查 `information_schema` | hard_lock 前补证并存档 |

## 4. 试点放行结论

- **允许试点**：在预发/小范围用户中开启 `capabilityLayer`，按 [pilot-enable-runbook.md](pilot-enable-runbook.md) 执行 10 项冒烟。
- **不放行 hard_lock**：等试点观察 1–2 周、确认客户端升级与无异常后，另开窗口。
- **放行条件**：试点期间不公开分享 AnonKey/直连接口；发现直写异常或审计缺口立即记录并评估是否提前 hard_lock。
- **回滚**：按 [production-change-decision.md](production-change-decision.md) 分层执行（关开关 → down SQL → revert）。
