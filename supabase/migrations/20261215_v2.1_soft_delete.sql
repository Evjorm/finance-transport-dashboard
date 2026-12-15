-- =====================================================================
-- v2.1 软删除（up）
-- 目标：删除项目不再物理删行，只写 deleted_at；前端读取按 deleted_at 过滤
-- 回滚：执行同目录 20261215_v2.1_soft_delete_down.sql
-- 说明：口令校验复用现有 edit_code_ok(p_code)，与 save_project 保持一致
-- =====================================================================

begin;

-- 1) 删除标记列
alter table public.projects add column if not exists deleted_at timestamptz;
alter table public.projects add column if not exists deleted_by text;
alter table public.projects add column if not exists deleted_client text;

comment on column public.projects.deleted_at is '软删除时间；NULL 表示未删除';
comment on column public.projects.deleted_by is '执行删除的操作人（记录人姓名）';
comment on column public.projects.deleted_client is '执行删除的客户端标识，便于排查多端误删';

-- 2) 读取过滤用索引
create index if not exists idx_projects_deleted_at on public.projects (deleted_at);

-- 3) 软删除 RPC：只写标记，不删行；写 change_log 审计
create or replace function public.delete_project(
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
  -- 口令校验：沿用项目现有的 edit_code_ok 函数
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

  -- 不存在或已删除：幂等返回，不报错（前端重复提交不会卡住）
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
    null;   -- 审计表未就绪不影响删除本身
  end;

  return jsonb_build_object('ok', true, 'id', v_row.id, 'deleted_at', v_row.deleted_at);
end;
$$;

revoke all on function public.delete_project(text, text, text, text) from public;
grant execute on function public.delete_project(text, text, text, text) to anon, authenticated;

commit;
