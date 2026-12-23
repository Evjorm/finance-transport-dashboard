-- ============================================================
-- 20261223_03 DOWN：还原 l3_patch_project 到改造前原文
-- ------------------------------------------------------------
-- 重放 db/backup/20261223_03/functions/ 下的 pg_get_functiondef 原文，末尾 md5 断言。
-- 凭据：本文件不含任何连接串或口令
-- ============================================================

begin;

CREATE OR REPLACE FUNCTION public.l3_patch_project(p_id text, p_fields jsonb, p_base jsonb, p_version integer, p_token text, p_actor text DEFAULT NULL::text, p_client text DEFAULT NULL::text, p_op text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_tier      text;
  v_actor     text;
  v_cur       jsonb;
  v_accept    jsonb := '{}'::jsonb;
  v_conflicts jsonb := '{}'::jsonb;
  v_key       text;
  v_cols      text;
  v_sel       text;
  v_new       jsonb;
  v_row       jsonb;
  v_version   int;
begin
  v_tier  := public.app_check_token(p_token, 'L3');
  v_actor := coalesce(nullif(p_actor, ''), public.app_token_actor(p_token), '未署名');

  select to_jsonb(t) into v_cur from public.projects t where t.id = p_id for update;
  if v_cur is null then
    raise exception '项目不存在或已删除' using errcode = 'P0002';
  end if;

  for v_key in select jsonb_object_keys(coalesce(p_fields, '{}'::jsonb)) loop
    if v_key not in ('id','version','issue','created_at','updated_at','updated_by',
                     'deleted_at','deleted_by','deleted_client')
       and exists (select 1 from information_schema.columns c
                    where c.table_schema = 'public' and c.table_name = 'projects'
                      and c.column_name = v_key) then
      if coalesce(v_cur->v_key, 'null'::jsonb) = coalesce(p_base->v_key, 'null'::jsonb) then
        v_accept := v_accept || jsonb_build_object(v_key, p_fields->v_key);
      else
        v_conflicts := v_conflicts || jsonb_build_object(
          v_key, jsonb_build_object('from', v_cur->v_key, 'to', p_fields->v_key));
      end if;
    end if;
  end loop;

  if v_accept <> '{}'::jsonb then
    v_new := v_cur || v_accept;
    select string_agg(quote_ident(c.column_name), ', ' order by c.ordinal_position),
           string_agg('r.' || quote_ident(c.column_name), ', ' order by c.ordinal_position)
      into v_cols, v_sel
      from information_schema.columns c
     where c.table_schema = 'public' and c.table_name = 'projects'
       and c.column_name not in ('id','version','issue','created_at','updated_at','updated_by',
                                 'deleted_at','deleted_by','deleted_client')
       and coalesce(c.is_generated, 'NEVER') = 'NEVER'
       and coalesce(c.is_identity, 'NO') = 'NO';
    execute format(
      'update public.projects t set (%s, version) = (select %s, coalesce(r.version, 0) + 1 from jsonb_populate_record(null::public.projects, $1) r) where t.id = $2 returning to_jsonb(t)',
      v_cols, v_sel)
      into v_row using v_new, p_id;
  else
    v_row := v_cur;
  end if;

  v_version := coalesce((v_row->>'version')::int, 0);
  perform public.app_log(p_id, v_row->>'name', 'projects', coalesce(p_op, '编辑项目'),
                         v_actor, p_client,
                         jsonb_build_object('summary', coalesce(p_op, '编辑项目'),
                                            'fields', v_accept, 'conflicts', v_conflicts),
                         v_tier);
  return jsonb_build_object('version', v_version, 'row', v_row, 'conflicts', v_conflicts);
end $function$;

do $chk$
declare v_bad int;
begin
  select count(*) into v_bad from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname = 'l3_patch_project'
     and md5(pg_get_functiondef(p.oid)) <> '3a0668887a4ea9c327873e840260caa1';
  if v_bad > 0 then raise exception '回滚自检失败：md5 与基线不符'; end if;
  raise notice '回滚完成：l3_patch_project md5 已回到基线';
end
$chk$;

commit;

select p.proname, md5(pg_get_functiondef(p.oid)) as md5_now,
       (p.prosrc like '%audit-gate:20261223_03%') as still_patched
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public' and p.proname = 'l3_patch_project';
