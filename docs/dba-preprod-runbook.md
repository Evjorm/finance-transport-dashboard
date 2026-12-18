# 预发执行单：v2.2 权限（L1/L3/L4）

> 版本：v2.2 · 分支 `integration/v2.1`（部署前以该分支最新提交为准：`git log -1 --oneline`）· 开关 `capabilityLayer` 默认关闭
> 目标：预发验证权限 SQL、口令 seed、三档登录与 62 条前端回归；**不执行生产库**
> 代号：`PRE-YYYYMMDD` ｜ 窗口：待定 ｜ DBA：______ ｜ 前端：______ ｜ 项目经理：______ ｜ 观察人：______

## 0. 前置检查（全部通过才继续）

```sql
-- ① v2.1 软删除/版本列：应返回 5 行
select column_name from information_schema.columns
 where table_schema='public' and table_name='projects'
   and column_name in ('deleted_at','deleted_by','deleted_client','version','issue')
 order by column_name;

-- ② weekly_progress 唯一键：indexdef 必须包含 (project_id, stage_key, week_key)
select indexdef from pg_indexes
 where schemaname='public' and tablename='weekly_progress';

-- ③ change_log 列：需含 project_id, project_name, table_name, op, actor, client, detail, created_at
select column_name, data_type from information_schema.columns
 where table_schema='public' and table_name='change_log' order by ordinal_position;
```

- [ ] ①②③ 结果已截图留档，缺列/缺唯一键 → **停止**，回报前端补迁移，不现场改表。
- [ ] 备份 1：`pg_dump "$PREPROD_DB_URL" -Fc -f pre_v22_$(date +%Y%m%d_%H%M).dump`
- [ ] 备份 2：看板「🔌 后端 → 🧯 数据安全 → ⬇ 全量 JSON 备份」，文件存仓库外。
- [ ] 预发环境无真实业务数据写入；`git status` 干净，当前在 `integration/v2.1`。

## 1. 执行权限 SQL

```bash
psql "$PREPROD_DB_URL" -v ON_ERROR_STOP=1 \
  -f supabase/migrations/20261216_v2.2_permissions.sql
```

- [ ] 无报错（脚本自带事务）；失败自动整体回滚，粘贴完整报错给前端。
- [ ] 校验对象：`app_config`、`app_session`、`app_auth_attempt`、`projects_public`、`weekly_progress_public`、`change_log.actor_tier` 均存在。
- [ ] **本窗口不执行** `20261216_v2.2_hard_lock.sql`。

## 2. Seed 口令哈希（不写明文）

> 口令由项目经理线下交付给 DBA；只在执行会话中出现，禁止写入仓库、工单、聊天记录、shell 历史文件。

**方式 A（推荐，Supabase SQL Editor）**：把 `<L3口令>` / `<L4口令>` 临时替换后执行，执行完清空编辑器：

```sql
insert into public.app_config(key, value) values
  ('edit_code_hash',  public.app_hash_code('<L3口令>')),
  ('admin_code_hash', public.app_hash_code('<L4口令>'))
on conflict (key) do update set value = excluded.value, updated_at = now();

-- 校验：只应看到两个哈希前缀，不出现明文
select key, left(value, 7) as hash_prefix, updated_at from public.app_config order by key;
```

**方式 B（psql，口令走环境变量，避免落盘）**：

```bash
read -rs PREPROD_EDIT_CODE; read -rs PREPROD_ADMIN_CODE; export PREPROD_EDIT_CODE PREPROD_ADMIN_CODE
psql "$PREPROD_DB_URL" -v ON_ERROR_STOP=1 <<'SQL'
\getenv EDIT_CODE PREPROD_EDIT_CODE
\getenv ADMIN_CODE PREPROD_ADMIN_CODE
insert into public.app_config(key, value) values
  ('edit_code_hash',  public.app_hash_code(:'EDIT_CODE')),
  ('admin_code_hash', public.app_hash_code(:'ADMIN_CODE'))
on conflict (key) do update set value=excluded.value, updated_at=now();
SQL
```

- [ ] 两个哈希已写入；`select key from app_config;` 返回 `admin_code_hash`、`edit_code_hash`。
- [ ] 明文未落任何文件；执行完 `unset PREPROD_EDIT_CODE PREPROD_ADMIN_CODE`。

## 3. `verify_code` 三档 + 限流验证（SQL Editor）

```sql
-- L3：应返回 ok=true, tier=L3, token 长度 64
select public.verify_code('<L3口令>', 'DBA-L3', 'dba-pre-l3');
-- L4：应返回 ok=true, tier=L4
select public.verify_code('<L4口令>', 'DBA-L4', 'dba-pre-l4');
-- 错误口令：应返回 ok=false, error=口令不正确
select public.verify_code('wrong-code', 'DBA-X', 'dba-pre-x');

-- 限流：先清计数，再连续错 5 次，第 6 次应返回「尝试过于频繁（5 次/15 分钟）」
delete from public.app_auth_attempt where client='dba-pre-rl';
select public.verify_code('wrong-code', 'DBA-RL', 'dba-pre-rl');  -- 重复执行 5 次
select public.verify_code('<L4口令>', 'DBA-RL', 'dba-pre-rl');    -- 第 6 次：应被限流（即使是正确口令）
```

- [ ] L3 / L4 / 错误口令三个返回符合预期。
- [ ] 第 6 次返回 `ok=false` 且含「频繁」；记录返回 JSON 截图。
- [ ] 验证后清理：`delete from public.app_auth_attempt where client like 'dba-pre-%';`
- [ ] 顺带确认 token 生效：`select tier, expires_at from app_session order by created_at desc limit 3;`（有效期约 8 小时）。

## 4. 前端验证（预发页面）

- [ ] 关闭状态下打开看板 →「🔌 后端 → v2.1 新路径开关」勾选 **v2.2 权限层** → 保存。
- [ ] 顶栏出现 `🔑 L1 只读` 与 `🖨 打印/PDF`；导出/导入/变更日志/后端配置隐藏。
- [ ] 点 `🔑` 输入 L4 管理口令 → 徽标变 `L4 管理员`，导出/导入/变更日志/后端配置出现。
- [ ] L3 口令登录 → `L3 岗位编辑`，只能看到本人负责项目；退出后回到 L1。

### 62 条回归清单（勾满即通过）

**旧路径回退（开关关闭，7）**
- [ ] 1 `can(editProject/export/delete)` 与 v2.1 等价
- [ ] 2 不做 L3 可见范围过滤
- [ ] 3 身份/打印按钮隐藏
- [ ] 4 新增/编辑可用
- [ ] 5 写请求走 `save_project`
- [ ] 6 未调用 `l3_save_project`
- [ ] 7 导出入口可见

**L1 只读（7）**
- [ ] 8 等级 L1
- [ ] 9 可浏览、可打印
- [ ] 10 无 Excel 导出
- [ ] 11 无编辑/删除
- [ ] 12 无导入/变更日志/后端配置
- [ ] 13 可见全部项目
- [ ] 14 新增/编辑弹窗被拦

**L3 岗位编辑（21）**
- [ ] 15 可编辑、可录周报
- [ ] 16 无 Excel 导出，仅打印/PDF
- [ ] 17 无删除/恢复/回收站清理
- [ ] 18 无导入/变更日志/后端配置
- [ ] 19 只显示客户经理或行业总监=本人的项目
- [ ] 20 看板卡片数=本人项目数
- [ ] 21 统计总数=本人项目数
- [ ] 22 阶段条合计=本人项目数
- [ ] 23 问题汇总只含本人项目
- [ ] 24 打开他人项目详情被拦
- [ ] 25 本人项目详情可打开
- [ ] 26 详情有编辑、无删除
- [ ] 27 直接调导出被拦
- [ ] 28 保存走 `l3_save_project` 带 token
- [ ] 29 未调用旧 `save_project`
- [ ] 30 周报写走 `l3_save_weekly`（审计留痕）
- [ ] 31 问题写走 `l3_save_issue`（含 actor/client）
- [ ] 32 删除被前端拦截
- [ ] 33 服务端 42501 时保存返回失败
- [ ] 34 服务端 42501 时删除返回失败
- [ ] 35 清空负责人保存提示「将看不到」

**L4 管理员（5）**
- [ ] 36 可见全部项目
- [ ] 37 统计总数为全部
- [ ] 38 台账+问题导出入口可见
- [ ] 39 负责人缺失提示可见（N 个项目）
- [ ] 40 可打开任意项目详情

**会话与降级（9）**
- [ ] 41 过期 token 降为 L1
- [ ] 42 过期提示重新登录
- [ ] 43 限流后不签发凭证
- [ ] 44 限流提示可见
- [ ] 45 限流后仍无导出
- [ ] 46 L4 登录后全开
- [ ] 47 登录保留记录人 actor
- [ ] 48 离线= L1、显式提示
- [ ] 49 离线仍可浏览/打印

**L4 专属操作（9）**
- [ ] 50 删除走 `l4_delete_project` 带 token
- [ ] 51 删除后进回收站、列表移除
- [ ] 52 变更日志走 `l4_change_log`
- [ ] 53 未匿名直查 `change_log`
- [ ] 54 读取走 `projects_public`
- [ ] 55 `deleted_at` 行被过滤
- [ ] 56 本机墓碑被过滤
- [ ] 57 周报读 `weekly_progress_public`
- [ ] 58 变更日志含 actor/tier/项目/操作

**试点补充（4）**
- [ ] 59 L3 可见范围忽略空格/大小写
- [ ] 60 L3 记录人为空时看不到任何项目
- [ ] 61 负责人两项为空的项目 L3 不可见
- [ ] 62 L4 提示中的缺失数量与台账一致

> 结果记录：通过 ___ / 62 ｜ 失败项编号与截图：____________________

## 5. 回滚（目标 10 分钟内）

**R1 关开关（≤2 分钟，首选）**：L4 登录 →「🔌 后端 → 新路径开关」取消 **v2.2 权限层** → 保存。
无 L4 会话时，在浏览器控制台执行后刷新：

```js
const k='finance_transport_dashboard_features';
const f=JSON.parse(localStorage.getItem(k)||'{}'); f.capabilityLayer=false;
localStorage.setItem(k,JSON.stringify(f)); sessionStorage.removeItem('finance_transport_auth');
location.reload();
```

**R2 数据库 down（≤5 分钟）**：

```bash
psql "$PREPROD_DB_URL" -v ON_ERROR_STOP=1 \
  -f supabase/migrations/20261216_v2.2_permissions_down.sql
```

> down 只删 v2.2 对象，不动 v2.1 软删除/周报列；已执行 hard_lock 时先跑 hard_lock_down（本窗口未执行）。

**R3 代码回退（≤5 分钟）**：

```bash
git revert --no-edit -m 1 <integration/v2.1 的 v2.2 合并提交>   # 仅预发分支，不碰 main
```

- [ ] R1 后刷新：旧口令路径可读写、导出/删除入口恢复。
- [ ] 任一 RPC 报 42501/缺函数且 10 分钟内无法定位 → 立即 R1+R2，保留现场截图。
- [ ] 回滚后清理本机：`sessionStorage.removeItem('finance_transport_auth'); location.reload();`

## 6. 时间窗口与分工

- 建议窗口：工作日 **20:00–22:00**（低峰），预留 90 分钟；回滚窗口 ≤10 分钟。
- DBA：备份、执行 up/down、seed、SQL 验证、留存截图。
- 前端：开关与 62 条回归、失败项定位、必要时 revert。
- 项目经理：口令交付与销毁、窗口协调、回滚决策。
- hard_lock：本窗口不执行；观察 1–2 周无异常后另行申请低峰窗口。

## 7. 交付物

- [ ] up/down 执行日志（含时间戳）
- [ ] 前置检查、seed 校验、`verify_code` 三档与限流返回截图
- [ ] 62 条回归结果（通过数/失败编号）
- [ ] 是否回滚及原因
