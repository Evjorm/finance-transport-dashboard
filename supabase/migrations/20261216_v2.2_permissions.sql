-- =====================================================================
-- v2.2 最小权限体系（L1 只读 / L3 岗位编辑 / L4 管理员）
-- 依赖：先执行 v2.1 软删除迁移（projects.deleted_at 等列）
-- 说明：
--   1) 本迁移不破坏现有读写：不 revoke 基表 select / 写权限，
--      便于前端开关 capabilityLayer 关闭时完全走旧路径；
--      真正收回匿名读写请另执行 20261216_v2.2_hard_lock.sql（灰度后再上）。
--   2) 未写入任何真实口令；口令只存 bcrypt 哈希，seed 示例见文件末尾注释。
--   3) 仅脚本级编写与审阅，未连接生产库；上线前请在预发库执行并由 DBA 复核
--      change_log 列名（project_id/project_name/table_name/op/actor/client/detail）。
-- =====================================================================
begin;

create extension if not exists pgcrypto;

-- ---------- 配置 / 会话 / 限流 ----------
create table if not exists public.app_config (
  key        text primary key,
  value      text not null,
  updated_at timestamptz not null default now()
);

create table if not exists public.app_session (
  token_hash text primary key,
  tier       text not null check (tier in ('L1', 'L3', 'L4')),
  actor      text,
  client     text,
  created_at timestamptz not null default now(),
  expires_at timestamptz not null
);

create table if not exists public.app_auth_attempt (
  id     bigserial primary key,
  client text,
  actor  text,
  ok     boolean not null default false,
  at     timestamptz not null default now()
);
create index if not exists app_auth_attempt_client_at
  on public.app_auth_attempt (client, at desc);

-- 审计表补一列记录操作等级（只经 L4 RPC 读取）
alter table if exists public.change_log add column if not exists actor_tier text;

alter table public.app_config        enable row level security;
alter table public.app_session       enable row level security;
alter table public.app_auth_attempt  enable row level security;
revoke all on public.app_config, public.app_session, public.app_auth_attempt
  from anon, authenticated;

-- ---------- 基础函数 ----------
create or replace function public.app_tier_rank(p_tier text)
returns int language sql immutable as $$
  select case p_tier when 'L4' then 4 when 'L3' then 3 when 'L1' then 1 else 0 end
$$;

create or replace function public.app_hash_code(p_code text)
returns text language sql set search_path = public, extensions as $$
  select crypt(p_code, gen_salt('bf', 12))
$$;

-- 口令校验 + 8 小时 token 签发；不抛异常（失败要能被计数限流）
create or replace function public.verify_code(
  p_code   text,
  p_actor  text default '未署名',
  p_client text default null
) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare
  v_fails   int;
  v_tier    text;
  v_edit    text;
  v_admin   text;
  v_legacy  boolean := false;
  v_token   text;
  v_expires timestamptz := now() + interval '8 hours';
  v_hash    text;
begin
  if p_code is null or length(btrim(p_code)) = 0 then
    return jsonb_build_object('ok', false, 'error', '请输入口令');
  end if;

  -- 5 次 / 15 分钟（按客户端标识；无 client 时按 actor 兜底）
  select count(*) into v_fails
    from public.app_auth_attempt
   where ok = false
     and at > now() - interval '15 minutes'
     and (client is not distinct from nullif(p_client, '')
          or (p_client is null and actor is not distinct from nullif(p_actor, '')));
  if v_fails >= 5 then
    return jsonb_build_object('ok', false, 'error', '口令尝试过于频繁（5 次/15 分钟），请稍后再试');
  end if;

  select value into v_admin from public.app_config where key = 'admin_code_hash';
  select value into v_edit  from public.app_config where key = 'edit_code_hash';

  if v_admin is not null and crypt(p_code, v_admin) = v_admin then
    v_tier := 'L4';
  elsif v_edit is not null and crypt(p_code, v_edit) = v_edit then
    v_tier := 'L3';
  else
    -- 兼容期：v2.1 的 edit_code_ok 若仍存在，用它兜底识别 L3
    if to_regprocedure('public.edit_code_ok(text)') is not null then
      begin
        execute 'select public.edit_code_ok($1)' into v_legacy using p_code;
      exception when others then
        v_legacy := false;
      end;
      if v_legacy then v_tier := 'L3'; end if;
    end if;
  end if;

  if v_tier is null then
    insert into public.app_auth_attempt(client, actor, ok) values (p_client, p_actor, false);
    -- 顺手清理一天前的尝试记录，避免表无限增长
    delete from public.app_auth_attempt where at < now() - interval '1 day';
    return jsonb_build_object('ok', false, 'error', '口令不正确');
  end if;

  insert into public.app_auth_attempt(client, actor, ok) values (p_client, p_actor, true);
  delete from public.app_session where expires_at < now() - interval '1 day';

  v_token := encode(gen_random_bytes(32), 'hex');
  v_hash  := encode(digest(v_token, 'sha256'), 'hex');
  insert into public.app_session(token_hash, tier, actor, client, expires_at)
  values (v_hash, v_tier, p_actor, p_client, v_expires);

  return jsonb_build_object(
    'ok', true,
    'tier', v_tier,
    'token', v_token,
    'expires_at', v_expires
  );
end $$;

-- token → tier（不足等级直接抛错，服务端不信任前端判定）
create or replace function public.app_check_token(p_token text, p_min_tier text)
returns text
language plpgsql security definer set search_path = public, extensions as $$
declare
  v_tier    text;
  v_expires timestamptz;
  v_hash    text;
begin
  if p_token is null or length(p_token) < 16 then
    raise exception '缺少登录凭证，请重新登录' using errcode = '28000';
  end if;
  v_hash := encode(digest(p_token, 'sha256'), 'hex');
  select tier, expires_at into v_tier, v_expires
    from public.app_session where token_hash = v_hash;
  if v_tier is null then
    raise exception '登录已失效，请重新登录' using errcode = '28000';
  end if;
  if v_expires <= now() then
    delete from public.app_session where token_hash = v_hash;
    raise exception '登录已过期（凭证 8 小时），请重新登录' using errcode = '28000';
  end if;
  if public.app_tier_rank(v_tier) < public.app_tier_rank(p_min_tier) then
    raise exception '权限不足：需要 % 及以上' , p_min_tier using errcode = '42501';
  end if;
  return v_tier;
end $$;

create or replace function public.app_token_actor(p_token text)
returns text language plpgsql security definer set search_path = public, extensions as $$
declare
  v_actor text;
begin
  if p_token is null then return null; end if;
  select actor into v_actor from public.app_session
   where token_hash = encode(digest(p_token, 'sha256'), 'hex');
  return v_actor;
end $$;

-- 写留痕：每次写操作都落 change_log（actor = 填写人，actor_tier = 当前等级）
create or replace function public.app_log(
  p_project_id   text,
  p_project_name text,
  p_table        text,
  p_op           text,
  p_actor        text,
  p_client       text,
  p_detail       jsonb,
  p_tier         text
) returns void language plpgsql security definer set search_path = public as $$
begin
  insert into public.change_log(project_id, project_name, table_name, op, actor, client, detail, actor_tier)
  values (p_project_id, p_project_name, p_table, p_op,
          nullif(p_actor, ''), nullif(p_client, ''), p_detail, p_tier);
end $$;

-- 项目整行 upsert（L3/L4 共用；version 自增）
create or replace function public.app_upsert_project(
  p_row jsonb, p_actor text, p_client text, p_tier text, p_op text
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_row     jsonb;
  v_id      text := nullif(p_row->>'id', '');
begin
  if v_id is null then
    raise exception '缺少项目 ID' using errcode = '22023';
  end if;
  insert into public.projects (
    id, name, description, account_manager, industry_director, status,
    pre_selection_done, pre_selection_completed, pre_selection_started,
    bid_date, bid_result, bid_completed, bid_started,
    sign_date, sign_completed, sign_started,
    deliver_date, deliver_completed, deliver_started,
    payment_date, payment_completed, payment_started,
    contract_amount, remarks
  ) values (
    v_id,
    coalesce(p_row->>'name', ''),
    nullif(p_row->>'description', ''),
    nullif(p_row->>'account_manager', ''),
    nullif(p_row->>'industry_director', ''),
    coalesce(nullif(p_row->>'status', ''), 'active'),
    nullif(p_row->>'pre_selection_done', '')::date,
    coalesce((p_row->>'pre_selection_completed')::boolean, false),
    coalesce((p_row->>'pre_selection_started')::boolean, false),
    nullif(p_row->>'bid_date', '')::date,
    nullif(p_row->>'bid_result', ''),
    coalesce((p_row->>'bid_completed')::boolean, false),
    coalesce((p_row->>'bid_started')::boolean, false),
    nullif(p_row->>'sign_date', '')::date,
    coalesce((p_row->>'sign_completed')::boolean, false),
    coalesce((p_row->>'sign_started')::boolean, false),
    nullif(p_row->>'deliver_date', '')::date,
    coalesce((p_row->>'deliver_completed')::boolean, false),
    coalesce((p_row->>'deliver_started')::boolean, false),
    nullif(p_row->>'payment_date', '')::date,
    coalesce((p_row->>'payment_completed')::boolean, false),
    coalesce((p_row->>'payment_started')::boolean, false),
    nullif(p_row->>'contract_amount', '')::numeric,
    nullif(p_row->>'remarks', '')
  )
  on conflict (id) do update set
    name                   = excluded.name,
    description            = excluded.description,
    account_manager        = excluded.account_manager,
    industry_director      = excluded.industry_director,
    status                 = excluded.status,
    pre_selection_done     = excluded.pre_selection_done,
    pre_selection_completed= excluded.pre_selection_completed,
    pre_selection_started  = excluded.pre_selection_started,
    bid_date               = excluded.bid_date,
    bid_result             = excluded.bid_result,
    bid_completed          = excluded.bid_completed,
    bid_started            = excluded.bid_started,
    sign_date              = excluded.sign_date,
    sign_completed         = excluded.sign_completed,
    sign_started           = excluded.sign_started,
    deliver_date           = excluded.deliver_date,
    deliver_completed      = excluded.deliver_completed,
    deliver_started        = excluded.deliver_started,
    payment_date           = excluded.payment_date,
    payment_completed      = excluded.payment_completed,
    payment_started        = excluded.payment_started,
    contract_amount        = excluded.contract_amount,
    remarks                = excluded.remarks,
    version                = coalesce(public.projects.version, 0) + 1
  returning to_jsonb(public.projects) into v_row;

  perform public.app_log(v_id, v_row->>'name', 'projects', coalesce(p_op, '保存项目'),
                         p_actor, p_client, jsonb_build_object('summary', coalesce(p_op, '保存项目')), p_tier);
  return jsonb_build_object('version', coalesce((v_row->>'version')::int, 0), 'row', v_row);
end $$;

-- ---------- L3：岗位编辑 ----------
create or replace function public.l3_save_project(p_row jsonb, p_token text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_tier  text;
  v_actor text;
begin
  v_tier  := public.app_check_token(p_token, 'L3');
  v_actor := coalesce(public.app_token_actor(p_token), '未署名');
  return public.app_upsert_project(p_row, v_actor, null, v_tier, '保存项目');
end $$;

-- 字段级增量：只写「相对基线未变」的列，被他人改过的列回 conflicts
create or replace function public.l3_patch_project(
  p_id text, p_fields jsonb, p_base jsonb, p_version int,
  p_token text, p_actor text default null, p_client text default null, p_op text default null
) returns jsonb
language plpgsql security definer set search_path = public as $$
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
end $$;

create or replace function public.l3_save_issue(
  p_id text, p_issue jsonb, p_token text, p_actor text default null, p_client text default null
) returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_tier  text;
  v_actor text;
  v_row   jsonb;
begin
  v_tier  := public.app_check_token(p_token, 'L3');
  v_actor := coalesce(nullif(p_actor, ''), public.app_token_actor(p_token), '未署名');
  update public.projects set issue = p_issue
   where id = p_id and deleted_at is null
   returning to_jsonb(public.projects) into v_row;
  if v_row is null then
    raise exception '项目不存在或已删除' using errcode = 'P0002';
  end if;
  perform public.app_log(p_id, v_row->>'name', 'projects', '问题闭环',
                         v_actor, p_client,
                         jsonb_build_object('summary', '问题闭环', 'issue', p_issue), v_tier);
  return jsonb_build_object('issue', v_row->'issue', 'version', v_row->'version');
end $$;

-- 节点级增量：base 不符的字段记 conflicts，不覆盖他人改动
create or replace function public.l3_patch_issue(
  p_id text, p_ops jsonb, p_deliver_date date, p_token text,
  p_actor text default null, p_client text default null, p_op text default null, p_summary text default null
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_tier     text;
  v_actor    text;
  v_issue    jsonb;
  v_items    jsonb;
  v_op       jsonb;
  v_patch    jsonb;
  v_base     jsonb;
  v_key      text;
  v_idx      int;
  v_conf     jsonb := '[]'::jsonb;
  v_row      jsonb;
begin
  v_tier  := public.app_check_token(p_token, 'L3');
  v_actor := coalesce(nullif(p_actor, ''), public.app_token_actor(p_token), '未署名');

  select coalesce(t.issue, '{}'::jsonb), to_jsonb(t)
    into v_issue, v_row
    from public.projects t where t.id = p_id for update;
  if v_row is null then
    raise exception '项目不存在或已删除' using errcode = 'P0002';
  end if;

  v_items := coalesce(v_issue->'items', '[]'::jsonb);
  for v_op in select * from jsonb_array_elements(coalesce(p_ops, '[]'::jsonb)) loop
    v_patch := coalesce(v_op->'patch', '{}'::jsonb);
    v_base  := coalesce(v_op->'base', '{}'::jsonb);
    if (v_op->>'idx') is null then
      for v_key in select jsonb_object_keys(v_patch) loop
        if coalesce(v_issue->v_key, 'null'::jsonb) = coalesce(v_base->v_key, 'null'::jsonb) then
          v_issue := jsonb_set(v_issue, array[v_key], v_patch->v_key, true);
        else
          v_conf := v_conf || jsonb_build_array(jsonb_build_object('field', v_key));
        end if;
      end loop;
    else
      v_idx := (v_op->>'idx')::int;
      if v_idx is not null and v_idx >= 0 and v_idx < jsonb_array_length(v_items) then
        for v_key in select jsonb_object_keys(v_patch) loop
          if coalesce(v_items->v_idx->v_key, 'null'::jsonb) = coalesce(v_base->v_key, 'null'::jsonb) then
            v_items := jsonb_set(v_items, array[v_idx::text, v_key], v_patch->v_key, true);
          else
            v_conf := v_conf || jsonb_build_array(jsonb_build_object('idx', v_idx, 'field', v_key));
          end if;
        end loop;
      end if;
    end if;
  end loop;

  if jsonb_array_length(v_items) > 0 or v_issue ? 'items' then
    v_issue := jsonb_set(v_issue, array['items'], v_items, true);
  end if;
  v_issue := jsonb_set(v_issue, array['updatedAt'],
                       to_jsonb((extract(epoch from now()) * 1000)::bigint), true);

  update public.projects
     set issue = v_issue,
         deliver_date = coalesce(p_deliver_date, deliver_date)
   where id = p_id
   returning to_jsonb(public.projects) into v_row;

  perform public.app_log(p_id, v_row->>'name', 'projects', coalesce(p_op, '问题节点更新'),
                         v_actor, p_client,
                         jsonb_build_object('summary', coalesce(p_summary, p_op, '问题节点更新'),
                                            'conflicts', v_conf),
                         v_tier);
  return jsonb_build_object('issue', v_row->'issue', 'deliver_date', v_row->>'deliver_date',
                            'version', v_row->'version', 'conflicts', v_conf);
end $$;

create or replace function public.l3_save_weekly(p_row jsonb, p_token text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_tier  text;
  v_actor text;
  v_pid   text := nullif(p_row->>'project_id', '');
begin
  v_tier  := public.app_check_token(p_token, 'L3');
  v_actor := coalesce(public.app_token_actor(p_token), '未署名');
  if v_pid is null then
    raise exception '缺少项目 ID' using errcode = '22023';
  end if;
  if not exists (select 1 from public.projects where id = v_pid and deleted_at is null) then
    raise exception '项目不存在或已删除' using errcode = 'P0002';
  end if;
  insert into public.weekly_progress (
    project_id, stage_key, week_key, progress_date, percent, note, problem, recorder, updated_at
  ) values (
    v_pid, p_row->>'stage_key', p_row->>'week_key',
    nullif(p_row->>'progress_date', '')::date,
    coalesce(nullif(p_row->>'percent', '')::numeric, 0),
    coalesce(p_row->>'note', ''), coalesce(p_row->>'problem', ''),
    coalesce(nullif(p_row->>'recorder', ''), v_actor), now()
  )
  on conflict (project_id, stage_key, week_key) do update set
    progress_date = excluded.progress_date,
    percent       = excluded.percent,
    note          = excluded.note,
    problem       = excluded.problem,
    recorder      = excluded.recorder,
    updated_at    = now();

  perform public.app_log(v_pid, null, 'weekly_progress', '周进度',
                         v_actor, null,
                         jsonb_build_object('summary', concat('周进度 ', coalesce(p_row->>'week_key', '')),
                                            'stage_key', p_row->>'stage_key',
                                            'note', p_row->>'note'),
                         v_tier);
  return jsonb_build_object('ok', true);
end $$;

-- ---------- L4：管理员专属 ----------
create or replace function public.l4_delete_project(
  p_id text, p_token text, p_actor text default null, p_client text default null
) returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_tier  text;
  v_actor text;
  v_row   jsonb;
begin
  v_tier  := public.app_check_token(p_token, 'L4');
  v_actor := coalesce(nullif(p_actor, ''), public.app_token_actor(p_token), '未署名');
  update public.projects
     set deleted_at = now(), deleted_by = v_actor, deleted_client = p_client
   where id = p_id and deleted_at is null
   returning to_jsonb(public.projects) into v_row;
  if v_row is null then
    return jsonb_build_object('deleted', false, 'id', p_id);
  end if;
  perform public.app_log(p_id, v_row->>'name', 'projects', '删除项目',
                         v_actor, p_client, jsonb_build_object('summary', '删除项目（进入 30 天回收站）'), v_tier);
  return jsonb_build_object('deleted', true, 'id', p_id, 'deleted_at', v_row->'deleted_at');
end $$;

create or replace function public.l4_restore_project(
  p_id text, p_token text, p_actor text default null, p_client text default null
) returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_tier  text;
  v_actor text;
  v_row   jsonb;
begin
  v_tier  := public.app_check_token(p_token, 'L4');
  v_actor := coalesce(nullif(p_actor, ''), public.app_token_actor(p_token), '未署名');
  update public.projects
     set deleted_at = null, deleted_by = null, deleted_client = null
   where id = p_id and deleted_at is not null
   returning to_jsonb(public.projects) into v_row;
  if v_row is null then
    return jsonb_build_object('restored', false, 'id', p_id);
  end if;
  perform public.app_log(p_id, v_row->>'name', 'projects', '恢复项目',
                         v_actor, p_client, jsonb_build_object('summary', '从回收站恢复'), v_tier);
  return jsonb_build_object('restored', true, 'id', p_id);
end $$;

create or replace function public.l4_purge_deleted(p_token text, p_days int default 30)
returns jsonb language plpgsql security definer set search_path = public as $$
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
end $$;

create or replace function public.l4_import_projects(p_rows jsonb, p_token text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_tier  text;
  v_actor text;
  v_row   jsonb;
  v_count int := 0;
begin
  v_tier  := public.app_check_token(p_token, 'L4');
  v_actor := coalesce(public.app_token_actor(p_token), '未署名');
  for v_row in select * from jsonb_array_elements(coalesce(p_rows, '[]'::jsonb)) loop
    perform public.app_upsert_project(v_row, v_actor, null, v_tier, '导入项目');
    v_count := v_count + 1;
  end loop;
  return jsonb_build_object('imported', v_count);
end $$;

-- which = 'edit'（L3 编辑口令）/ 'admin'（L4 管理口令）；只存 bcrypt 哈希
create or replace function public.l4_set_code(p_which text, p_new_code text, p_token text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_tier  text;
  v_actor text;
  v_key   text;
begin
  v_tier  := public.app_check_token(p_token, 'L4');
  v_actor := coalesce(public.app_token_actor(p_token), '未署名');
  if p_which not in ('edit', 'admin') then
    raise exception '口令类型只能是 edit 或 admin' using errcode = '22023';
  end if;
  if p_new_code is null or length(btrim(p_new_code)) < 6 then
    raise exception '口令至少 6 位' using errcode = '22023';
  end if;
  v_key := case p_which when 'admin' then 'admin_code_hash' else 'edit_code_hash' end;
  insert into public.app_config(key, value, updated_at)
  values (v_key, public.app_hash_code(btrim(p_new_code)), now())
  on conflict (key) do update set value = excluded.value, updated_at = now();
  perform public.app_log(null, null, 'app_config', '更新口令',
                         v_actor, null,
                         jsonb_build_object('summary', concat('更新口令：', p_which), 'which', p_which), v_tier);
  return jsonb_build_object('ok', true, 'which', p_which);
end $$;

create or replace function public.l4_change_log(
  p_token text, p_limit int default 300, p_project_id text default null
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_tier text;
  v_out  jsonb;
begin
  v_tier := public.app_check_token(p_token, 'L4');
  select coalesce(jsonb_agg(to_jsonb(x) order by x.created_at desc), '[]'::jsonb)
    into v_out
    from (
      select *
        from public.change_log
       where (p_project_id is null or project_id = p_project_id)
       order by created_at desc
       limit least(greatest(coalesce(p_limit, 300), 1), 1000)
    ) x;
  return v_out;
end $$;

-- ---------- 读取视图（过滤软删除行） ----------
do $$
begin
  if exists (select 1 from information_schema.columns
              where table_schema = 'public' and table_name = 'projects' and column_name = 'deleted_at') then
    execute 'create or replace view public.projects_public as
               select * from public.projects where deleted_at is null';
    execute 'grant select on public.projects_public to anon, authenticated';
    execute 'create or replace view public.weekly_progress_public as
               select w.* from public.weekly_progress w
               join public.projects p on p.id = w.project_id
              where p.deleted_at is null';
    execute 'grant select on public.weekly_progress_public to anon, authenticated';
  else
    raise notice 'projects.deleted_at 不存在，跳过视图创建（请先执行 v2.1 软删除迁移）';
  end if;
end $$;

-- ---------- 授权 ----------
grant execute on function public.verify_code(text, text, text) to anon, authenticated;
grant execute on function public.l3_save_project(jsonb, text) to anon, authenticated;
grant execute on function public.l3_patch_project(text, jsonb, jsonb, int, text, text, text, text) to anon, authenticated;
grant execute on function public.l3_save_issue(text, jsonb, text, text, text) to anon, authenticated;
grant execute on function public.l3_patch_issue(text, jsonb, date, text, text, text, text, text) to anon, authenticated;
grant execute on function public.l3_save_weekly(jsonb, text) to anon, authenticated;
grant execute on function public.l4_delete_project(text, text, text, text) to anon, authenticated;
grant execute on function public.l4_restore_project(text, text, text, text) to anon, authenticated;
grant execute on function public.l4_purge_deleted(text, int) to anon, authenticated;
grant execute on function public.l4_import_projects(jsonb, text) to anon, authenticated;
grant execute on function public.l4_set_code(text, text, text) to anon, authenticated;
grant execute on function public.l4_change_log(text, int, text) to anon, authenticated;

commit;

-- =====================================================================
-- 首次启用：把现有口令迁移为 bcrypt 哈希（示例，勿把真实口令提交到仓库）
-- 执行方式：在 Supabase SQL Editor 手工执行，口令只出现在你自己的会话里。
--
--   insert into public.app_config(key, value) values
--     ('edit_code_hash',  public.app_hash_code('<L3 编辑口令>')),
--     ('admin_code_hash', public.app_hash_code('<L4 管理口令>'))
--   on conflict (key) do update set value = excluded.value, updated_at = now();
--
-- 兼容期：未配置 admin_code_hash 时 verify_code 仍可用旧 edit_code_ok 识别 L3，
-- 前端会提示「兼容模式」；配置好两个哈希后该兜底自然不再命中。
-- =====================================================================
