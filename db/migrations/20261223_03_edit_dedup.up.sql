-- ============================================================
-- 20261223_03 UP：编辑路径去重（触发器唯一写入者）
-- ------------------------------------------------------------
-- 线上复核：编辑一次产生同微秒两条——
--   ① l3_patch_project 末尾 perform app_log(...) 写「编辑项目 / actor / client / tier」
--   ② 该函数动态 UPDATE projects 时，trg_projects_audit 因未设 app.* 写成
--      「旧版整行保存 / 未署名 / client 空」
-- version+1 由 UPDATE 语句自身（coalesce(r.version,0)+1）与触发器共同保证，
-- 因此只补 app.* 会话变量 + 删除 RPC 侧写日志，绝不能让触发器静默。
-- ------------------------------------------------------------
-- 只改 l3_patch_project：
--   1) 写库前 set_config('app.actor'/'app.client'/'app.op'/'app.summary'/'app.tier')；
--   2) 整段删除末尾 perform public.app_log(...)。
-- 不动：字段白名单、冲突判定、动态 UPDATE、version 计算、返回值结构、权限校验。
-- 已知副作用：v_accept 为空（无实际字段变化）时不再产生日志（此前由 app_log 记一条）。
-- 幂等标记：audit-gate:20261223_03
-- 回滚：20261223_03_edit_dedup.down.sql（重放备份原文 + md5 断言）
-- 凭据：本文件不含任何连接串或口令
-- ============================================================

begin;

do $mig$
declare
  c_marker constant text := 'audit-gate:20261223_03';
  c_cut    constant text := $s$  perform public.app_log(p_id, v_row->>'name', 'projects', coalesce(p_op, '编辑项目'),
                         v_actor, p_client,
                         jsonb_build_object('summary', coalesce(p_op, '编辑项目'),
                                            'fields', v_accept, 'conflicts', v_conflicts),
                         v_tier);$s$;
  c_anchor constant text := $s$  if v_accept <> '{}'::jsonb then$s$;
  c_block  constant text := $s$  -- 审计上下文：由 trg_projects_audit 唯一记账（不再调用 app_log）
  perform set_config('app.actor',   v_actor, true);
  perform set_config('app.client',  coalesce(p_client, ''), true);
  perform set_config('app.op',      coalesce(nullif(p_op, ''), '编辑项目'), true);
  perform set_config('app.summary',
    coalesce(nullif(p_op, ''), '编辑项目')
    || case when v_conflicts <> '{}'::jsonb
            then '（冲突 ' || (select count(*) from jsonb_object_keys(v_conflicts)) || ' 条）' else '' end, true);
  perform set_config('app.tier',    coalesce(v_tier, ''), true);

$s$;
  c_mark   constant text := $s$  -- [audit-gate:20261223_03] 原 perform app_log(...) 已移除，改由 trg_projects_audit 记账$s$;
  v_def text;
  v_n   int;
  v_cnt int;
begin
  select count(*) into v_cnt from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname = 'l3_patch_project';
  if v_cnt <> 1 then raise exception 'l3_patch_project 重载数 = %（预期 1）', v_cnt; end if;

  select pg_get_functiondef(p.oid) into v_def
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname = 'l3_patch_project';
  v_def := replace(v_def, E'\r\n', E'\n');

  if position(c_marker in v_def) > 0 then
    raise notice 'l3_patch_project 已打补丁，跳过';
  else
    v_n := (length(v_def) - length(replace(v_def, c_cut, ''))) / length(c_cut);
    if v_n <> 1 then raise exception 'app_log 片段命中 % 次（预期 1）', v_n; end if;
    v_def := replace(v_def, c_cut, c_mark);

    v_n := (length(v_def) - length(replace(v_def, c_anchor, ''))) / length(c_anchor);
    if v_n <> 1 then raise exception '写库锚点命中 % 次（预期 1）', v_n; end if;
    v_def := replace(v_def, c_anchor, c_block || c_anchor);

    v_n := (length(v_def) - length(replace(v_def, c_marker, ''))) / length(c_marker);
    if v_n <> 1 then raise exception '标记出现 % 次（预期 1）', v_n; end if;

    execute v_def;
    raise notice '已更新 l3_patch_project';
  end if;

  select count(*) into v_cnt from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname='public' and p.proname='l3_patch_project' and p.prosrc like '%public.app_log(%';
  if v_cnt <> 0 then raise exception '自检失败：仍在调用 app_log'; end if;

  select count(*) into v_cnt from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname='public' and p.proname='l3_patch_project' and p.prosrc like '%app.tier%';
  if v_cnt <> 1 then raise exception '自检失败：set_config(app.tier) 未就位'; end if;

  raise notice '迁移完成：l3_patch_project 已改为触发器唯一记账';
end
$mig$;

commit;

select p.proname, md5(pg_get_functiondef(p.oid)) as md5_after,
       (p.prosrc like '%audit-gate:20261223_03%') as patched,
       (p.prosrc like '%public.app_log(%') as calls_app_log
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public' and p.proname = 'l3_patch_project';
