-- ============================================================
-- 20261222_01 VERIFY：方案 A 三点验证（在预发库执行，需一次整段跑完以复用临时表）
-- ------------------------------------------------------------
-- 验证目标：
--   V1 走 RPC 删除/恢复各一次 → 每次事务只有 1 条 change_log，且带 actor 与 tier
--   V2 绕过 RPC 直写基表 public.projects → 旧触发器仍然记账（审计无盲区）
--   V3 up 幂等 + down 还原 → 函数 md5 回到迁移前（见 down.sql 末尾比对）
-- 前置：
--   1) 已执行 inspect.sql，记录 trigger_name / function_signature / function_md5_before / max_id
--   2) 准备一个可用于验证的项目 id 与编辑口令，下面以 :proj_id / :edit_code 占位，
--      请在执行前替换成本次验证的临时值；口令不要写进任何提交文件
-- 状态：仓库未连接数据库，本脚本【未执行】，以下均为待执行步骤
-- ============================================================

-- ---------- 0. 基线快照（先跑这一段，再跑 V1 / V2） ----------
create temp table _vfy_base as
select coalesce(max(id), 0)                     as max_id,
       now()                                    as started_at
  from public.change_log;

select * from _vfy_base;

-- 记录迁移前函数指纹（与 inspect.sql 1.1 / 1.4 的 function_md5_before 应一致）
create temp table _vfy_md5_before as
select 'trigger:' || t.tgname                   as obj,
       p.oid::regprocedure::text                as signature,
       md5(pg_get_functiondef(p.oid))           as md5
  from pg_trigger t
  join pg_proc p on p.oid = t.tgfoid
 where t.tgrelid = 'public.projects'::regclass
   and not t.tgisinternal
union all
select 'app_log',
       p.oid::regprocedure::text,
       md5(pg_get_functiondef(p.oid))
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public'
   and p.proname = 'app_log';

select * from _vfy_md5_before order by obj;


-- ============================================================
-- V1  RPC 路径：删除 / 恢复各一次，期望每个事务 1 条、带 actor + tier
-- ============================================================
-- V1-a 「删除」语义：把 status 改为 archived（字段级 RPC，前端删除流即走此函数）
select public.patch_project(
         p_id      => '请替换为验证项目ID',
         p_fields  => jsonb_build_object('status', 'archived'),
         p_base    => jsonb_build_object('status', 'active'),
         p_version => 0,
         p_code    => '请替换为编辑口令',
         p_actor   => 'verify-20261222',
         p_client  => 'verify-client-20261222',
         p_op      => '验证-删除'
       );

-- V1-b 「恢复」语义：status 改回 active
select public.patch_project(
         p_id      => '请替换为验证项目ID',
         p_fields  => jsonb_build_object('status', 'active'),
         p_base    => jsonb_build_object('status', 'archived'),
         p_version => 0,
         p_code    => '请替换为编辑口令',
         p_actor   => 'verify-20261222',
         p_client  => 'verify-client-20261222',
         p_op      => '验证-恢复'
       );

-- V1-c 判定（主判据）：每组 (project_id, created_at) 必须恰好 1 条
--      注意：20261222 实测 change_log 未署名记录数 = 0，说明旧触发器写的 actor 很可能是字符串
--      '未署名'（前端 actorName() 也是这个默认值），因此不能用 actor is null 区分新旧路径，
--      只以「每事务组条数」为准；legacy_like 仅作观察列，不参与判定
select project_id,
       created_at,
       count(*)                                                    as all_rows,
       count(*) filter (where actor is null or actor = '未署名')       as legacy_like_rows,
       string_agg(coalesce(op, '?'), ' | ' order by id)              as ops,
       array_agg(id order by id)                                     as ids
  from public.change_log
 where id > (select max_id from _vfy_base)
 group by project_id, created_at
 order by created_at;

-- V1-c2 横看幸存记录的形态：期望 op 为 '验证-删除'/'验证-恢复'（即新路径 p_op 写入的那条），
--       而不是旧触发器的 'insert' / '旧版整行保存'；detail 应带 summary 或 before/after 结构
select id, op, actor, created_at,
       left(detail::text, 200) as detail_head
  from public.change_log
 where id > (select max_id from _vfy_base)
 order by id;

-- V1-d 同一微秒双写检测（迁移生效后新增区间内应返回 0 行）
select project_id, created_at, count(*) as rows_in_same_microsecond
  from public.change_log
 where id > (select max_id from _vfy_base)
 group by project_id, created_at
having count(*) > 1;

-- V1-e 【BEFORE 触发器专项必验】确认闸门没有把真实写入吞掉
--      期望 status = active（V1-b 写入已落库）；若仍是 archived，说明闸门返回语义错误，立即执行 down.sql
select id, name, status, version, updated_at
  from public.projects
 where id = '请替换为验证项目ID';


-- ============================================================
-- V2  绕过 RPC 直写基表：旧触发器必须继续记账（审计无盲区）
--     注意：需以 postgres / service_role 执行，anon 角色对 projects 无 UPDATE 权限
-- ============================================================
-- V2-a 直接 UPDATE 基表（不经过 app_log，因此不会被闸门静默）
update public.projects
   set remarks = coalesce(remarks, '') || ' [audit-probe:20261222]'
 where id = '请替换为验证项目ID';

-- V2-b 判定：应新增且仅新增 1 条 actor 为 null 的记录，detail 非空（含变更列集合）
select id, project_id, op, actor, created_at, detail
  from public.change_log
 where id > (select max_id from _vfy_base)
 order by id desc
 limit 5;

-- V2-c 还原探针字段（同样会产生 1 条直写审计记录，属预期，不清理 change_log）
update public.projects
   set remarks = nullif(replace(coalesce(remarks, ''), ' [audit-probe:20261222]', ''), '')
 where id = '请替换为验证项目ID';


-- ============================================================
-- V3  幂等与回滚校验
-- ============================================================
-- V3-a 幂等：再次执行 up 脚本 → 应全部打印「跳过（已注入过…）」，且下面 md5 不变
select t.tgname                       as trigger_name,
       p.oid::regprocedure::text       as trigger_function,
       md5(pg_get_functiondef(p.oid))  as md5_after_second_up
  from pg_trigger t
  join pg_proc p on p.oid = t.tgfoid
 where t.tgrelid = 'public.projects'::regclass
   and not t.tgisinternal;

-- V3-b 回滚：执行 down 脚本，然后比对 obj 级 md5 是否与 _vfy_md5_before 完全一致
select b.obj,
       b.signature,
       b.md5                                  as md5_before,
       md5(pg_get_functiondef(p.oid))         as md5_after_down,
       (b.md5 = md5(pg_get_functiondef(p.oid))) as restored_identical
  from _vfy_md5_before b
  join pg_proc p on p.oid::regprocedure::text = b.signature
 order by b.obj;

-- V3-c 回滚后回归：再走一次 RPC，双写应「恢复」为 2 条（说明 down 真正还原、便于复现问题）
select project_id,
       created_at,
       count(*)                       as all_rows,
       count(*) filter (where actor is null) as unsigned_rows
  from public.change_log
 where id > (select max_id from _vfy_base)
 group by project_id, created_at
 order by created_at desc
 limit 3;


-- ============================================================
-- 附：历史存量重复对的体检（只读，不做清理）
-- ============================================================
select count(*) as legacy_dup_pairs
  from (
    select project_id, created_at
      from public.change_log
     group by project_id, created_at
    having count(*) > 1
  ) d;
