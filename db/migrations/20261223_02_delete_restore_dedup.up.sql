-- ============================================================
-- 20261223_02 UP：删除/恢复路径去重（触发器唯一写入者）
-- ------------------------------------------------------------
-- 背景：delete_project / l4_delete_project / l4_restore_project / l4_purge_deleted
--       都是「UPDATE/DELETE projects 后自己再写一条 change_log」，
--       与 trg_projects_audit() 的记录重复（同事务同微秒 2 条）。
-- ------------------------------------------------------------
-- 做法：每个函数改为在写库前 set_config('app.actor'/'app.client'/'app.op'/'app.summary'/'app.tier')，
--       然后只做 UPDATE/DELETE，删掉函数内显式写 change_log / 调 app_log 的那一段，
--       由 trg_projects_audit() 唯一记账（含 actor 与 actor_tier）。
--       权限校验（edit_code_ok / app_check_token）与返回结构（jsonb 键）完全保留。
-- 不动：表结构、触发器定义、app_log 本体（仍保留供其它路径使用）、上一轮已改的 3 个函数。
-- 幂等：标记 audit-gate:20261223_02
-- 事务：整段 begin/commit，任一自检失败整段回滚
-- 回滚：20261223_02_delete_restore_dedup.down.sql（重放备份原文 + md5 断言）
-- 凭据：本文件不含任何连接串或口令
-- ============================================================

begin;

do $mig$
declare
  c_marker constant text := 'audit-gate:20261223_02';

  v_def text;
  v_n int;
  v_cnt int;
  v_patched int := 0;
  c_mark_line constant text := '  -- [audit-gate:20261223_02] 原显式写 change_log 已移除，改由 trg_projects_audit 记账';
  c_cut text;
  c_anchor text;
  c_block text;begin
  -- 准备 delete_project 的替换常量
  c_cut := $s$  begin
    insert into public.change_log (project_id, project_name, op, actor, table_name, detail, created_at)
    values (
      p_id, v_row.name, '删除项目（软删除）', coalesce(p_actor, '未署名'), 'projects',
      jsonb_build_object(
        'summary', '项目已软删除，可由 DBA 恢复',
        'deleted_at', jsonb_build_object('from', '未删除', 'to', v_row.deleted_at)
      ),
      now()
    );
  exception when undefined_table or undefined_column then
    null;
  end;$s$;
  c_anchor := $s$  update public.projects
     set deleted_at = now(),$s$;
  c_block := $s$  -- 审计上下文：由 trg_projects_audit 唯一记账（不再本函数内写 change_log）
  perform set_config('app.actor',   coalesce(nullif(p_actor, ''), '未署名'), true);
  perform set_config('app.client',  coalesce(p_client, ''), true);
  perform set_config('app.op',      '删除项目（软删除）', true);
  perform set_config('app.summary', '项目已软删除，可由 DBA 恢复', true);
  perform set_config('app.tier',    '', true);

$s$;
  ---------------------------------------------------------------
  -- delete_project
  ---------------------------------------------------------------
  select count(*) into v_cnt from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname = 'delete_project';
  if v_cnt <> 1 then raise exception 'delete_project 重载数 = %（预期 1）', v_cnt; end if;

  select pg_get_functiondef(p.oid) into v_def
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname = 'delete_project';
  v_def := replace(v_def, E'\r\n', E'\n');

  if position(c_marker in v_def) > 0 then
    raise notice 'delete_project 已打补丁，跳过';
  else
    v_n := (length(v_def) - length(replace(v_def, c_cut, ''))) / length(c_cut);
    if v_n <> 1 then raise exception 'delete_project 旧日志片段命中 % 次（预期 1）', v_n; end if;
    v_def := replace(v_def, c_cut, c_mark_line);

    v_n := (length(v_def) - length(replace(v_def, c_anchor, ''))) / length(c_anchor);
    if v_n <> 1 then raise exception 'delete_project 写库锚点命中 % 次（预期 1）', v_n; end if;
    v_def := replace(v_def, c_anchor, c_block || c_anchor);

    v_n := (length(v_def) - length(replace(v_def, c_marker, ''))) / length(c_marker);
    if v_n <> 1 then raise exception 'delete_project 标记出现 % 次（预期 1）', v_n; end if;

    execute v_def;
    v_patched := v_patched + 1;
    raise notice '已更新 delete_project';
  end if;
  -- 准备 l4_delete_project 的替换常量
  c_cut := $s$  perform public.app_log(p_id, v_row->>'name', 'projects', '删除项目',
                         v_actor, p_client, jsonb_build_object('summary', '删除项目（进入 30 天回收站）'), v_tier);$s$;
  c_anchor := $s$  update public.projects as t
     set deleted_at = now(), deleted_by = v_actor, deleted_client = p_client$s$;
  c_block := $s$  -- 审计上下文：由 trg_projects_audit 唯一记账（不再调用 app_log）
  perform set_config('app.actor',   v_actor, true);
  perform set_config('app.client',  coalesce(p_client, ''), true);
  perform set_config('app.op',      '删除项目', true);
  perform set_config('app.summary', '删除项目（进入 30 天回收站）', true);
  perform set_config('app.tier',    coalesce(v_tier, ''), true);

$s$;
  ---------------------------------------------------------------
  -- l4_delete_project
  ---------------------------------------------------------------
  select count(*) into v_cnt from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname = 'l4_delete_project';
  if v_cnt <> 1 then raise exception 'l4_delete_project 重载数 = %（预期 1）', v_cnt; end if;

  select pg_get_functiondef(p.oid) into v_def
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname = 'l4_delete_project';
  v_def := replace(v_def, E'\r\n', E'\n');

  if position(c_marker in v_def) > 0 then
    raise notice 'l4_delete_project 已打补丁，跳过';
  else
    v_n := (length(v_def) - length(replace(v_def, c_cut, ''))) / length(c_cut);
    if v_n <> 1 then raise exception 'l4_delete_project 旧日志片段命中 % 次（预期 1）', v_n; end if;
    v_def := replace(v_def, c_cut, c_mark_line);

    v_n := (length(v_def) - length(replace(v_def, c_anchor, ''))) / length(c_anchor);
    if v_n <> 1 then raise exception 'l4_delete_project 写库锚点命中 % 次（预期 1）', v_n; end if;
    v_def := replace(v_def, c_anchor, c_block || c_anchor);

    v_n := (length(v_def) - length(replace(v_def, c_marker, ''))) / length(c_marker);
    if v_n <> 1 then raise exception 'l4_delete_project 标记出现 % 次（预期 1）', v_n; end if;

    execute v_def;
    v_patched := v_patched + 1;
    raise notice '已更新 l4_delete_project';
  end if;
  -- 准备 l4_restore_project 的替换常量
  c_cut := $s$  perform public.app_log(p_id, v_row->>'name', 'projects', '恢复项目',
                         v_actor, p_client, jsonb_build_object('summary', '从回收站恢复'), v_tier);$s$;
  c_anchor := $s$  update public.projects as t
     set deleted_at = null,$s$;
  c_block := $s$  -- 审计上下文：由 trg_projects_audit 唯一记账（不再调用 app_log）
  perform set_config('app.actor',   v_actor, true);
  perform set_config('app.client',  coalesce(p_client, ''), true);
  perform set_config('app.op',      '恢复项目', true);
  perform set_config('app.summary', '从回收站恢复', true);
  perform set_config('app.tier',    coalesce(v_tier, ''), true);

$s$;
  ---------------------------------------------------------------
  -- l4_restore_project
  ---------------------------------------------------------------
  select count(*) into v_cnt from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname = 'l4_restore_project';
  if v_cnt <> 1 then raise exception 'l4_restore_project 重载数 = %（预期 1）', v_cnt; end if;

  select pg_get_functiondef(p.oid) into v_def
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname = 'l4_restore_project';
  v_def := replace(v_def, E'\r\n', E'\n');

  if position(c_marker in v_def) > 0 then
    raise notice 'l4_restore_project 已打补丁，跳过';
  else
    v_n := (length(v_def) - length(replace(v_def, c_cut, ''))) / length(c_cut);
    if v_n <> 1 then raise exception 'l4_restore_project 旧日志片段命中 % 次（预期 1）', v_n; end if;
    v_def := replace(v_def, c_cut, c_mark_line);

    v_n := (length(v_def) - length(replace(v_def, c_anchor, ''))) / length(c_anchor);
    if v_n <> 1 then raise exception 'l4_restore_project 写库锚点命中 % 次（预期 1）', v_n; end if;
    v_def := replace(v_def, c_anchor, c_block || c_anchor);

    v_n := (length(v_def) - length(replace(v_def, c_marker, ''))) / length(c_marker);
    if v_n <> 1 then raise exception 'l4_restore_project 标记出现 % 次（预期 1）', v_n; end if;

    execute v_def;
    v_patched := v_patched + 1;
    raise notice '已更新 l4_restore_project';
  end if;
  -- 准备 l4_purge_deleted 的替换常量
  c_cut := $s$  if v_count > 0 then
    perform public.app_log(null, null, 'projects', '清理回收站',
                           v_actor, null,
                           jsonb_build_object('summary', concat('物理删除到期项目 ', v_count, ' 个')), v_tier);
  end if;$s$;
  c_anchor := $s$  delete from public.projects
   where deleted_at is not null$s$;
  c_block := $s$  -- 审计上下文：由 trg_projects_audit 唯一记账（每删一行记一条，op=清理回收站）
  perform set_config('app.actor',   v_actor, true);
  perform set_config('app.client',  '', true);
  perform set_config('app.op',      '清理回收站', true);
  perform set_config('app.summary', '回收站到期清理', true);
  perform set_config('app.tier',    coalesce(v_tier, ''), true);

$s$;
  ---------------------------------------------------------------
  -- l4_purge_deleted
  ---------------------------------------------------------------
  select count(*) into v_cnt from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname = 'l4_purge_deleted';
  if v_cnt <> 1 then raise exception 'l4_purge_deleted 重载数 = %（预期 1）', v_cnt; end if;

  select pg_get_functiondef(p.oid) into v_def
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname = 'l4_purge_deleted';
  v_def := replace(v_def, E'\r\n', E'\n');

  if position(c_marker in v_def) > 0 then
    raise notice 'l4_purge_deleted 已打补丁，跳过';
  else
    v_n := (length(v_def) - length(replace(v_def, c_cut, ''))) / length(c_cut);
    if v_n <> 1 then raise exception 'l4_purge_deleted 旧日志片段命中 % 次（预期 1）', v_n; end if;
    v_def := replace(v_def, c_cut, c_mark_line);

    v_n := (length(v_def) - length(replace(v_def, c_anchor, ''))) / length(c_anchor);
    if v_n <> 1 then raise exception 'l4_purge_deleted 写库锚点命中 % 次（预期 1）', v_n; end if;
    v_def := replace(v_def, c_anchor, c_block || c_anchor);

    v_n := (length(v_def) - length(replace(v_def, c_marker, ''))) / length(c_marker);
    if v_n <> 1 then raise exception 'l4_purge_deleted 标记出现 % 次（预期 1）', v_n; end if;

    execute v_def;
    v_patched := v_patched + 1;
    raise notice '已更新 l4_purge_deleted';
  end if;

  -- 收尾自检：四个函数都不再自写 change_log
  select count(*) into v_cnt
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public'
     and p.proname in ('delete_project','l4_delete_project','l4_restore_project','l4_purge_deleted')
     and p.prosrc like '%audit-gate:20261223_02%';
  if v_cnt <> 4 then raise exception '自检失败：仅 % / 4 个函数打上标记', v_cnt; end if;

  select count(*) into v_cnt
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public'
     and p.proname in ('delete_project','l4_delete_project','l4_restore_project','l4_purge_deleted')
     and p.prosrc like '%public.app_log(%';
  if v_cnt <> 0 then raise exception '自检失败：仍有 % 个函数调用 app_log', v_cnt; end if;

  select count(*) into v_cnt
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public'
     and p.proname in ('delete_project','l4_delete_project','l4_restore_project','l4_purge_deleted')
     and p.prosrc like '%insert into%change_log%';
  if v_cnt <> 0 then raise exception '自检失败：仍有 % 个函数自写 change_log', v_cnt; end if;

  select count(*) into v_cnt
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public'
     and p.proname in ('delete_project','l4_delete_project','l4_restore_project','l4_purge_deleted')
     and p.prosrc like '%app.tier%';
  if v_cnt <> 4 then raise exception '自检失败：set_config(app.tier) 仅 % / 4', v_cnt; end if;

  raise notice '迁移完成：本次更新 % 个函数', v_patched;
end
$mig$;

commit;

select p.proname, p.oid::regprocedure::text as sig, md5(pg_get_functiondef(p.oid)) as md5_after,
       (p.prosrc like '%audit-gate:20261223_02%') as patched,
       (p.prosrc like '%public.app_log(%') as calls_app_log,
       (p.prosrc like '%insert into%change_log%') as self_logs
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public'
   and p.proname in ('delete_project','l4_delete_project','l4_restore_project','l4_purge_deleted')
 order by p.proname;
