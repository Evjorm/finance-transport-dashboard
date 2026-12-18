-- =============================================================================
-- v2.2 变更后只读核验 SQL（供 DBA 在 dvkuppytthuaankknzbu 上执行）
-- 只读保证：BEGIN TRANSACTION READ ONLY + 末尾 ROLLBACK，脚本内无任何 DDL/DML
-- 使用方式：Supabase SQL Editor 逐段执行，或 psql -f 本文件；按每段「期望」核对
-- 注意：本脚本不查询任何口令明文，仅检查 app_config 的 key 是否存在
-- =============================================================================

begin transaction read only;
set local statement_timeout = '120s';

-- -----------------------------------------------------------------------------
-- 1. 迁移对象是否存在
-- -----------------------------------------------------------------------------
-- 1.1 表 / 视图
select o.name as object_name,
       o.kind,
       (to_regclass('public.' || o.name) is not null) as exists
  from (values
    ('app_config', 'table'),
    ('app_session', 'table'),
    ('app_auth_attempt', 'table'),
    ('projects_public', 'view'),
    ('weekly_progress_public', 'view')
  ) as o(name, kind)
 order by o.name;
-- 期望：5 行 exists 全为 true

-- 1.2 关键函数（按签名精确判断）
with expected(name, sig) as (values
    ('verify_code',        'public.verify_code(text,text,text)'),
    ('app_check_token',    'public.app_check_token(text,text)'),
    ('l3_save_project',    'public.l3_save_project(jsonb,text)'),
    ('l3_patch_project',   'public.l3_patch_project(text,jsonb,jsonb,integer,text,text,text,text)'),
    ('l3_save_issue',      'public.l3_save_issue(text,jsonb,text,text,text)'),
    ('l3_patch_issue',     'public.l3_patch_issue(text,jsonb,date,text,text,text,text,text)'),
    ('l3_save_weekly',     'public.l3_save_weekly(jsonb,text)'),
    ('l4_delete_project',  'public.l4_delete_project(text,text,text,text)'),
    ('l4_restore_project', 'public.l4_restore_project(text,text,text,text)'),
    ('l4_purge_deleted',   'public.l4_purge_deleted(text,integer)'),
    ('l4_import_projects', 'public.l4_import_projects(jsonb,text)'),
    ('l4_set_code',        'public.l4_set_code(text,text,text)'),
    ('l4_change_log',      'public.l4_change_log(text,integer,text)')
)
select name, sig, (to_regprocedure(sig) is not null) as exists
  from expected
 order by name;
-- 期望：13 行 exists 全为 true；缺哪个函数即为迁移未完成

-- 1.3 实际存在的 l3_* / l4_* 及辅助函数（含重载、owner、security definer）
select p.proname,
       pg_get_function_identity_arguments(p.oid) as args,
       pg_get_userbyid(p.proowner) as owner,
       p.prosecdef as security_definer
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public'
   and (p.proname like 'l3\_%' or p.proname like 'l4\_%'
        or p.proname in ('verify_code','app_check_token','app_token_actor','app_log','app_upsert_project','app_hash_code','app_tier_rank'))
 order by p.proname, args;

-- 1.4 change_log.actor_tier 是否已补列
select (count(*) > 0) as actor_tier_exists
  from information_schema.columns
 where table_schema = 'public' and table_name = 'change_log' and column_name = 'actor_tier';
-- 期望：true

-- -----------------------------------------------------------------------------
-- 2. e2e_% 残留（测试数据）
-- -----------------------------------------------------------------------------
-- 2.1 行数汇总
select 'projects.id' as scope, count(*) as rows
  from public.projects where left(lower(coalesce(id, '')), 4) = 'e2e_'
union all
select 'projects.name', count(*)
  from public.projects where left(lower(coalesce(name, '')), 4) = 'e2e_'
union all
select 'weekly_progress.project_id', count(*)
  from public.weekly_progress where left(lower(coalesce(project_id, '')), 4) = 'e2e_'
union all
select 'change_log.project_id', count(*)
  from public.change_log where left(lower(coalesce(project_id, '')), 4) = 'e2e_'
union all
select 'change_log.actor', count(*)
  from public.change_log where left(lower(coalesce(actor, '')), 4) = 'e2e_'
union all
select 'change_log.client', count(*)
  from public.change_log where left(lower(coalesce(client, '')), 4) = 'e2e_';
-- 期望：全部为 0；非 0 需在结果回报中列出并申请清理（清理不在本只读脚本内）

-- 2.2 样例（各取 10 行）
select 'projects' as src, id, name, deleted_at::text as extra
  from public.projects
 where left(lower(coalesce(id, '')), 4) = 'e2e_' or left(lower(coalesce(name, '')), 4) = 'e2e_'
 limit 10;

select 'weekly_progress' as src, project_id as id, stage_key || '/' || week_key as name, updated_at::text as extra
  from public.weekly_progress
 where left(lower(coalesce(project_id, '')), 4) = 'e2e_'
 limit 10;

select 'change_log' as src, coalesce(project_id, '-') as id, op as name,
       (coalesce(actor, '-') || ' / ' || coalesce(client, '-')) as extra
  from public.change_log
 where left(lower(coalesce(project_id, '')), 4) = 'e2e_'
    or left(lower(coalesce(actor, '')), 4) = 'e2e_'
    or left(lower(coalesce(client, '')), 4) = 'e2e_'
 limit 10;

-- -----------------------------------------------------------------------------
-- 3. 审计：最近 50 条 change_log + 疑似测试记录标记
-- -----------------------------------------------------------------------------
select created_at,
       op,
       actor,
       client,
       project_id,
       actor_tier,
       case
         when left(lower(coalesce(project_id, '')), 4) = 'e2e_'
           or left(lower(coalesce(actor, '')), 4) = 'e2e_'
           or left(lower(coalesce(client, '')), 4) = 'e2e_'
           or left(lower(coalesce(client, '')), 8) = 'dba-pre-'
           or lower(coalesce(actor, '')) in ('dba', 'dba-l3', 'dba-l4', 'dba-x', 'dba-rl')
           or lower(coalesce(actor, '')) like '%测试%'
           or lower(coalesce(op, '')) like '%测试%'
         then '疑似测试'
         else ''
       end as suspect
  from public.change_log
 order by created_at desc
 limit 50;
-- 期望：正式操作无 suspect 标记；出现「疑似测试」需在回报中列明并确认是否清理

-- -----------------------------------------------------------------------------
-- 4. 权限与 hard_lock 状态
-- -----------------------------------------------------------------------------
-- 4.1 基表 / 视图的 anon、authenticated 权限
select c.relname,
       has_table_privilege('anon', c.oid, 'SELECT') as anon_select,
       has_table_privilege('anon', c.oid, 'INSERT') as anon_insert,
       has_table_privilege('anon', c.oid, 'UPDATE') as anon_update,
       has_table_privilege('anon', c.oid, 'DELETE') as anon_delete,
       has_table_privilege('authenticated', c.oid, 'SELECT') as auth_select,
       has_table_privilege('authenticated', c.oid, 'INSERT') as auth_insert,
       has_table_privilege('authenticated', c.oid, 'UPDATE') as auth_update,
       has_table_privilege('authenticated', c.oid, 'DELETE') as auth_delete
  from pg_class c
  join pg_namespace n on n.oid = c.relnamespace
 where n.nspname = 'public'
   and c.relname in ('projects', 'weekly_progress', 'change_log',
                     'projects_public', 'weekly_progress_public')
 order by c.relname;
-- 期望（未执行 hard_lock）：anon/login 对 projects/weekly_progress 的 INSERT/UPDATE/DELETE 为 false
-- 期望（执行 hard_lock 后）：anon 的 projects SELECT=false、projects_public SELECT=true、change_log 全 false

-- 4.2 anon / authenticated 对 RPC 的 EXECUTE
select p.proname,
       pg_get_function_identity_arguments(p.oid) as args,
       has_function_privilege('anon', p.oid, 'EXECUTE') as anon_execute,
       has_function_privilege('authenticated', p.oid, 'EXECUTE') as auth_execute
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public'
   and (p.proname = 'verify_code' or p.proname like 'l3\_%' or p.proname like 'l4\_%')
 order by p.proname, args;
-- 期望：anon_execute / auth_execute 均为 true（等级校验在函数内部）

-- 4.3 hard_lock 是否执行（组合判断）
select
  (not has_table_privilege('anon', to_regclass('public.projects'), 'SELECT')) as projects_select_revoked,
  has_table_privilege('anon', to_regclass('public.projects_public'), 'SELECT') as projects_view_select,
  (not has_table_privilege('anon', to_regclass('public.change_log'), 'SELECT')) as change_log_select_revoked,
  case
    when (not has_table_privilege('anon', to_regclass('public.projects'), 'SELECT'))
         and has_table_privilege('anon', to_regclass('public.projects_public'), 'SELECT')
         and (not has_table_privilege('anon', to_regclass('public.change_log'), 'SELECT'))
      then 'hard_lock 已执行'
    else 'hard_lock 未执行'
  end as hard_lock_status;
-- 本窗口期望：hard_lock_status = hard_lock 未执行

-- -----------------------------------------------------------------------------
-- 5. 数据量与一致性
-- -----------------------------------------------------------------------------
select 'projects' as table_name, count(*) as rows from public.projects
union all
select 'weekly_progress', count(*) from public.weekly_progress
union all
select 'change_log', count(*) from public.change_log;

select count(*) as projects_deleted
  from public.projects where deleted_at is not null;
-- 期望：与回收站/删除记录数量一致；明显偏大需排查误删

-- 5.1 weekly_progress 重复键（应为空）
select project_id, stage_key, week_key, count(*) as dup_rows
  from public.weekly_progress
 group by project_id, stage_key, week_key
having count(*) > 1
 order by dup_rows desc
 limit 50;

select count(*) as duplicate_key_groups
  from (
    select 1
      from public.weekly_progress
     group by project_id, stage_key, week_key
    having count(*) > 1
  ) d;
-- 期望：duplicate_key_groups = 0

-- -----------------------------------------------------------------------------
-- 6. 两个口令配置是否存在（只查 key，不查 value）
-- -----------------------------------------------------------------------------
select k.key,
       (c.key is not null) as configured
  from (values ('edit_code_hash'), ('admin_code_hash')) as k(key)
  left join public.app_config c on c.key = k.key
 order by k.key;
-- 期望：两行 configured 均为 true

-- 6.1 会话与限流表概况（不含 token 哈希）
select tier, count(*) as sessions,
       min(created_at) as first_at, max(created_at) as last_at
  from public.app_session
 group by tier order by tier;

select count(*) as failed_attempts_15min
  from public.app_auth_attempt
 where ok = false and at > now() - interval '15 minutes';

rollback;

-- =============================================================================
-- 结果回报建议（复制填写）
-- 执行时间：____  执行人：____  数据库：dvkuppytthuaankknzbu（预发/生产：____）
-- 1 对象：____/5 表视图，____/13 函数，actor_tier：有/无
-- 2 e2e 残留：projects __ 行 / weekly __ 行 / change_log __ 行
-- 3 审计：最近 50 条中疑似测试 __ 条（编号/时间：____）
-- 4 权限：anon 写基表 开/关；hard_lock：已执行/未执行
-- 5 数据量：projects __ / weekly __ / change_log __；deleted_at 非空 __；重复键 __ 组
-- 6 口令配置：edit ____ / admin ____（存在/缺失）
-- 异常与截图：____
-- =============================================================================
