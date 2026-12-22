-- ============================================================
-- 20261222_01 步骤 1（只读）：定位 public.projects 上的历史遗留审计触发器
-- 目的：执行迁移前必须取得「触发器名 / 函数名 / 触发时机 / 原始函数源码 / 函数哈希」
-- 影响：全部为 SELECT，不写数据、不改结构、不加排他锁
-- 执行者：具备只读权限即可（postgres / service_role 亦可）
-- 状态：本仓库未连接线上库，本脚本未在线上执行
-- ============================================================

-- 1.0 change_log 真实列清单（先确认真实列名，再跑后面的语句；避免猜列名导致整段报错回滚）
select ordinal_position as pos,
       column_name,
       data_type,
       is_nullable,
       column_default
  from information_schema.columns
 where table_schema = 'public'
   and table_name = 'change_log'
 order by ordinal_position;

-- 1.1 触发器全貌（迁移报告需要记录的字段）
select t.tgname                                                    as trigger_name,
       p.proname                                                   as function_name,
       n.nspname                                                   as function_schema,
       l.lanname                                                   as language,
       pg_get_triggerdef(t.oid)                                    as trigger_def,
       case when (t.tgtype & 1) = 1 then 'ROW' else 'STATEMENT' end as trigger_level,
       case when (t.tgtype & 2) = 2 then 'BEFORE' else 'AFTER' end  as trigger_timing,
       concat_ws(',',
         case when (t.tgtype & 4)  = 4  then 'INSERT' end,
         case when (t.tgtype & 8)  = 8  then 'DELETE' end,
         case when (t.tgtype & 16) = 16 then 'UPDATE' end,
         case when (t.tgtype & 32) = 32 then 'TRUNCATE' end)       as trigger_events,
       t.tgdeferrable                                              as is_deferrable,
       t.tginitdeferred                                            as is_initially_deferred,
       (t.tgconstraint <> 0)                                       as is_constraint_trigger,
       t.tgenabled                                                 as enabled,   -- O=正常 D=禁用 R=replica A=always
       p.oid::regprocedure::text                                   as function_signature,
       md5(pg_get_functiondef(p.oid))                              as function_md5_before
  from pg_trigger t
  join pg_proc p    on p.oid = t.tgfoid
  join pg_namespace n on n.oid = p.pronamespace
  join pg_language l on l.oid = p.prolang
 where t.tgrelid = 'public.projects'::regclass
   and not t.tgisinternal
 order by t.tgname;

-- 1.2 与 change_log 相关的触发器（迁移只应命中这一类函数）
select t.tgname                                     as trigger_name,
       p.oid::regprocedure::text                     as function_signature,
       (p.prosrc ilike '%change_log%')               as writes_change_log
  from pg_trigger t
  join pg_proc p on p.oid = t.tgfoid
 where t.tgrelid = 'public.projects'::regclass
   and not t.tgisinternal;

-- 1.3 原始函数源码全文（存档用；down 兜底时要用这段原文）
--     把下一行的 proname 替换成 1.1 查到的 function_name 后再执行，结果整段存档
select p.oid::regprocedure::text as function_signature,
       pg_get_functiondef(p.oid) as function_definition
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public'
   and p.proname = '请替换为1.1查到的function_name';

-- 1.4 app_log 全部重载（迁移会逐一对「直接写 change_log」的重载注入标记）
select p.oid::regprocedure::text             as app_log_signature,
       l.lanname                             as language,
       (p.prosrc ilike '%change_log%')       as touches_change_log,
       (p.prosrc like '%audit-gate:20261222%') as already_patched,
       md5(pg_get_functiondef(p.oid))        as function_md5_before
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
  join pg_language l  on l.oid = p.prolang
 where n.nspname = 'public'
   and p.proname = 'app_log';

-- 1.5 现状：被审计的重复对（同项目 + 同一微秒时间戳出现 ≥2 条）
--     迁移不清理历史数据，此处仅作为执行前的基线快照
select project_id,
       created_at,
       count(*)                                              as rows_in_same_microsecond,
       count(*) filter (where actor is null)                  as unsigned_rows,
       count(*) filter (where actor is not null)              as signed_rows,
       array_agg(coalesce(op, '?') order by id)               as ops,
       array_agg(id order by id)                              as ids
  from public.change_log
 group by project_id, created_at
having count(*) > 1
 order by created_at desc
 limit 50;

-- 1.6 现状：旧路径（触发器写的）记录总量，逐项对照
--     注意：只用 actor 判定署名与否。实测该库 change_log 没有 tier 列（20261222 执行报 42703），
--     不要在只读体检脚本里引用 change_log 的可疑列，避免整段报错回滚、连累前面 1.1~1.5 的结果
select count(*)                                    as total_rows,
       count(*) filter (where actor is null)       as unsigned_rows,      -- 旧触发器写入（未署名）
       count(*) filter (where actor is not null)   as backend_rpc_rows,   -- v2.2 RPC/app_log 写入
       min(created_at)                             as first_row_at,
       max(created_at)                             as last_row_at,
       max(id)                                     as max_id
  from public.change_log;

-- 1.7 「标记前移」的契约核对：写 projects 的 RPC 是否都调用了 app_log
--     20261222 实测审计触发器是「立即 BEFORE」，标记必须前移到写 RPC 开头；
--     若某函数写了 projects 却没调 app_log，前移后该次写入将失去审计（盲区），必须先修代码再迁移
select p.oid::regprocedure::text                  as rpc_signature,
       (p.prosrc ilike '%update public.projects%' or p.prosrc ilike '%insert into public.projects%'
        or p.prosrc ilike '%update projects%'     or p.prosrc ilike '%insert into projects%')    as writes_projects,
       (p.prosrc ilike '%app_log%')               as calls_app_log,
       (p.prosrc like '%audit-gate:20261222%')    as already_patched
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public'
   and p.proname in ('save_project', 'save_project_issue', 'patch_project', 'patch_issue',
                     'save_weekly', 'delete_project')
 order by p.proname;
