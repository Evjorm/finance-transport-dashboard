-- ============================================================
-- 20261223_02 DOWN：还原删除/恢复相关 4 个函数到改造前原文
-- ------------------------------------------------------------
-- 原理：重放 db/backup/20261223_02/functions/ 下的 pg_get_functiondef 原文（保留原始 CRLF），
--       末尾对 4 个函数做 md5 断言，可证明字节级还原。
-- 不改表结构、不改触发器、不删数据；整段 begin/commit。
-- 凭据：本文件不含任何连接串或口令
-- ============================================================

begin;

-- ---- delete_project ----
CREATE OR REPLACE FUNCTION public.delete_project(p_id text, p_code text, p_actor text DEFAULT NULL::text, p_client text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_ok boolean;
  v_row public.projects;
begin
  begin
    select public.edit_code_ok(p_code) into v_ok;
  exception when undefined_function then
    raise exception 'edit_code_ok 未部署，请先执行口令校验相关迁移';
  end;

  if v_ok is not true then
    raise exception '编辑口令不正确，禁止删除';
  end if;

  update public.projects
     set deleted_at = now(),
         deleted_by = coalesce(p_actor, '未署名'),
         deleted_client = p_client
   where id = p_id
     and deleted_at is null
  returning * into v_row;

  if v_row.id is null then
    return jsonb_build_object('ok', false, 'reason', 'not_found_or_already_deleted');
  end if;

  begin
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
  end;

  return jsonb_build_object('ok', true, 'id', v_row.id, 'deleted_at', v_row.deleted_at);
end;
$function$;

-- ---- l4_delete_project ----
CREATE OR REPLACE FUNCTION public.l4_delete_project(p_id text, p_token text, p_actor text DEFAULT NULL::text, p_client text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_tier  text;
  v_actor text;
  v_row   jsonb;
begin
  v_tier  := public.app_check_token(p_token, 'L4');
  v_actor := coalesce(nullif(p_actor, ''), public.app_token_actor(p_token), '未署名');
  update public.projects as t
     set deleted_at = now(), deleted_by = v_actor, deleted_client = p_client
   where id = p_id and deleted_at is null
   returning to_jsonb(t) into v_row;
  if v_row is null then
    return jsonb_build_object('deleted', false, 'id', p_id);
  end if;
  perform public.app_log(p_id, v_row->>'name', 'projects', '删除项目',
                         v_actor, p_client, jsonb_build_object('summary', '删除项目（进入 30 天回收站）'), v_tier);
  return jsonb_build_object('deleted', true, 'id', p_id, 'deleted_at', v_row->'deleted_at');
end $function$;

-- ---- l4_restore_project ----
CREATE OR REPLACE FUNCTION public.l4_restore_project(p_id text, p_token text, p_actor text DEFAULT NULL::text, p_client text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_tier  text;
  v_actor text;
  v_row   jsonb;
begin
  v_tier  := public.app_check_token(p_token, 'L4');
  v_actor := coalesce(nullif(p_actor, ''), public.app_token_actor(p_token), '未署名');
  update public.projects as t
     set deleted_at = null, deleted_by = null, deleted_client = null
   where id = p_id and deleted_at is not null
   returning to_jsonb(t) into v_row;
  if v_row is null then
    return jsonb_build_object('restored', false, 'id', p_id);
  end if;
  perform public.app_log(p_id, v_row->>'name', 'projects', '恢复项目',
                         v_actor, p_client, jsonb_build_object('summary', '从回收站恢复'), v_tier);
  return jsonb_build_object('restored', true, 'id', p_id);
end $function$;

-- ---- l4_purge_deleted ----
CREATE OR REPLACE FUNCTION public.l4_purge_deleted(p_token text, p_days integer DEFAULT 30)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_tier  text;
  v_actor text;
  v_count int;
begin
  v_tier  := public.app_check_token(p_token, 'L4');
  v_actor := coalesce(public.app_token_actor(p_token), '未署名');
  delete from public.projects
   where deleted_at is not null
     and deleted_at < now() - make_interval(days => greatest(coalesce(p_days, 30), 1));
  get diagnostics v_count = row_count;
  if v_count > 0 then
    perform public.app_log(null, null, 'projects', '清理回收站',
                           v_actor, null,
                           jsonb_build_object('summary', concat('物理删除到期项目 ', v_count, ' 个')), v_tier);
  end if;
  return jsonb_build_object('purged', v_count);
end $function$;


do $chk$
declare v_bad int;
begin
  select count(*) into v_bad
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public'
     and p.proname in ('delete_project','l4_delete_project','l4_restore_project','l4_purge_deleted')
     and not ((p.proname = 'delete_project' and md5(pg_get_functiondef(p.oid)) = 'b6b287b8a52434030f5a75a93d6171d8')
       or (p.proname = 'l4_delete_project' and md5(pg_get_functiondef(p.oid)) = 'b5c180ea939283545c4707b5f5173f1c')
       or (p.proname = 'l4_restore_project' and md5(pg_get_functiondef(p.oid)) = '4ea031a7f801cb76cd04efd902befa98')
       or (p.proname = 'l4_purge_deleted' and md5(pg_get_functiondef(p.oid)) = 'af55bece9bee30290fccc9bbd8765ed6'));
  if v_bad > 0 then raise exception '回滚自检失败：% 个函数 md5 与基线不符', v_bad; end if;
  raise notice '回滚完成：4 个函数 md5 与基线一致';
end
$chk$;

commit;

select p.proname, p.oid::regprocedure::text as sig, md5(pg_get_functiondef(p.oid)) as md5_now,
       (p.prosrc like '%audit-gate:20261223_02%') as still_patched
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public'
   and p.proname in ('delete_project','l4_delete_project','l4_restore_project','l4_purge_deleted')
 order by p.proname;
