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
$function$
