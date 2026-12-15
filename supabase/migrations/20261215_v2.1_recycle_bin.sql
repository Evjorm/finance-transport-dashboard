-- =====================================================================
-- v2.1 软删除回收站（up）：30 天保留 + 恢复 + 到期清理
-- 依赖：20261215_v2.1_soft_delete.sql（projects.deleted_at 与 delete_project）
-- 回滚：执行同目录 20261215_v2.1_recycle_bin_down.sql
-- 注意：purge_deleted_projects 会物理删除超期行，属不可恢复操作
-- =====================================================================

begin;

-- 1) 恢复：清空删除标记（幂等，未删除或不存在时返回 ok=false）
create or replace function public.restore_project(
  p_id text,
  p_code text,
  p_actor text default null,
  p_client text default null
) returns jsonb
language plpgsql
security definer
set search_path = public
as $$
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
    raise exception '编辑口令不正确，禁止恢复';
  end if;

  update public.projects
     set deleted_at = null,
         deleted_by = null,
         deleted_client = null
   where id = p_id
     and deleted_at is not null
  returning * into v_row;

  if v_row.id is null then
    return jsonb_build_object('ok', false, 'reason', 'not_found_or_not_deleted');
  end if;

  begin
    insert into public.change_log (project_id, project_name, op, actor, table_name, detail, created_at)
    values (p_id, v_row.name, '恢复项目（回收站）', coalesce(p_actor, '未署名'), 'projects',
            jsonb_build_object('summary', '从回收站恢复项目'), now());
  exception when undefined_table or undefined_column then
    null;
  end;

  return jsonb_build_object('ok', true, 'id', v_row.id);
end;
$$;

revoke all on function public.restore_project(text, text, text, text) from public;
grant execute on function public.restore_project(text, text, text, text) to anon, authenticated;

-- 2) 到期清理：物理删除超过保留天数的软删除行
create or replace function public.purge_deleted_projects(
  p_code text,
  p_days integer default 30
) returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_ok boolean;
  v_count integer := 0;
begin
  begin
    select public.edit_code_ok(p_code) into v_ok;
  exception when undefined_function then
    raise exception 'edit_code_ok 未部署，请先执行口令校验相关迁移';
  end;

  if v_ok is not true then
    raise exception '编辑口令不正确，禁止清理回收站';
  end if;

  if p_days is null or p_days < 1 then
    p_days := 30;
  end if;

  delete from public.projects
   where deleted_at is not null
     and deleted_at < now() - (p_days::text || ' days')::interval;

  get diagnostics v_count = row_count;

  return jsonb_build_object('ok', true, 'purged', v_count, 'days', p_days);
end;
$$;

revoke all on function public.purge_deleted_projects(text, integer) from public;
grant execute on function public.purge_deleted_projects(text, integer) to anon, authenticated;

commit;
