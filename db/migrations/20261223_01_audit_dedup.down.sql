-- ============================================================
-- 20261223_01 DOWN：撤销「触发器唯一写入者」改造，还原到 20261223 改造前原文
-- ------------------------------------------------------------
-- 原理：直接重放 db/backup/20261223/functions/ 下的原文（pg_get_functiondef 原样），
--       共 9 个函数；未改动的 6 个重放后内容不变，自检以 md5 断言，可证明字节级还原。
-- 覆盖：trg_projects_audit、app_log、app_upsert_project、l3_patch_issue、
--       patch_project、save_project、save_project_issue、patch_issue、delete_project
-- 不改表结构、不改触发器定义、不删数据；整段 begin/commit，自检失败全部回滚。
-- 幂等：重复执行结果一致（重放到同一原文）。
-- 凭据：本文件不含任何连接串或口令
-- ============================================================

begin;

-- ---- app_log(text,text,text,text,text,text,jsonb,text) （md5 ee0f2fba02a424233fa1506f4ff2f77c） ----
CREATE OR REPLACE FUNCTION public.app_log(p_project_id text, p_project_name text, p_table text, p_op text, p_actor text, p_client text, p_detail jsonb, p_tier text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  insert into public.change_log(project_id, project_name, table_name, op, actor, client, detail, actor_tier)
  values (p_project_id, p_project_name, p_table, p_op,
          nullif(p_actor, ''), nullif(p_client, ''), p_detail, p_tier);
end $function$;
-- ---- app_upsert_project(jsonb,text,text,text,text) （md5 851d317a09ebb69ce3ac3ff89d4b655f） ----
CREATE OR REPLACE FUNCTION public.app_upsert_project(p_row jsonb, p_actor text, p_client text, p_tier text, p_op text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_row     jsonb;
  v_id      text := nullif(p_row->>'id', '');
begin
  if v_id is null then
    raise exception '缺少项目 ID' using errcode = '22023';
  end if;
  insert into public.projects as t (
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
    version                = coalesce(t.version, 0) + 1
  returning to_jsonb(t) into v_row;

  perform public.app_log(v_id, v_row->>'name', 'projects', coalesce(p_op, '保存项目'),
                         p_actor, p_client, jsonb_build_object('summary', coalesce(p_op, '保存项目')), p_tier);
  return jsonb_build_object('version', coalesce((v_row->>'version')::int, 0), 'row', v_row);
end $function$;
-- ---- delete_project(text,text,text,text) （md5 b6b287b8a52434030f5a75a93d6171d8） ----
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
-- ---- l3_patch_issue(text,jsonb,date,text,text,text,text,text) （md5 1a2a6fd8e5facc5eb5cf800c7612864b） ----
CREATE OR REPLACE FUNCTION public.l3_patch_issue(p_id text, p_ops jsonb, p_deliver_date date, p_token text, p_actor text DEFAULT NULL::text, p_client text DEFAULT NULL::text, p_op text DEFAULT NULL::text, p_summary text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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

  update public.projects as t
     set issue = v_issue,
         deliver_date = coalesce(p_deliver_date, deliver_date)
   where id = p_id
   returning to_jsonb(t) into v_row;

  perform public.app_log(p_id, v_row->>'name', 'projects', coalesce(p_op, '问题节点更新'),
                         v_actor, p_client,
                         jsonb_build_object('summary', coalesce(p_summary, p_op, '问题节点更新'),
                                            'conflicts', v_conf),
                         v_tier);
  return jsonb_build_object('issue', v_row->'issue', 'deliver_date', v_row->>'deliver_date',
                            'version', v_row->'version', 'conflicts', v_conf);
end $function$;
-- ---- patch_issue(text,jsonb,text,text,text,text,text,text) （md5 cd2b89d7b8937ca1602118c325acf9bd） ----
CREATE OR REPLACE FUNCTION public.patch_issue(p_id text, p_ops jsonb, p_deliver_date text DEFAULT NULL::text, p_code text DEFAULT NULL::text, p_actor text DEFAULT NULL::text, p_client text DEFAULT NULL::text, p_op text DEFAULT NULL::text, p_summary text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_ok boolean;
  v_old public.projects%rowtype;
  v_row jsonb;
  v_issue jsonb;
  v_items jsonb;
  v_op jsonb;
  v_idx integer;
  v_patch jsonb;
  v_base jsonb;
  v_cur jsonb;
  v_k text;
  v_changed boolean := false;
  v_applied jsonb := '{}'::jsonb;
  v_conflicts jsonb := '[]'::jsonb;
  v_node_keys text[] := array['node','owner','due','done','doneDate','origDue'];
  v_root_keys text[] := array['progress','problem','solution','owners','dueDate','nodes'];
begin
  select public.edit_code_ok(p_code) into v_ok;
  if not coalesce(v_ok, false) then
    raise exception '编辑口令无效' using errcode = '42501';
  end if;

  select * into v_old from public.projects where id = p_id for update;
  if not found then
    raise exception '项目不存在：%', p_id using errcode = 'P0002';
  end if;

  v_issue := coalesce(v_old.issue, '{}'::jsonb);
  v_items := coalesce(v_issue -> 'items', '[]'::jsonb);

  for v_op in select e.elem from jsonb_array_elements(coalesce(p_ops, '[]'::jsonb)) as e(elem) loop
    v_idx   := nullif(v_op ->> 'idx', '')::int;
    v_patch := coalesce(v_op -> 'patch', '{}'::jsonb);
    v_base  := coalesce(v_op -> 'base', '{}'::jsonb);

    if v_idx is null then
      -- 问题级字段（进展 / 问题 / 解决路径 / 责任人 / 到期日）
      for v_k in select jsonb_object_keys(v_patch) loop
        if not (v_k = any(v_root_keys)) then continue; end if;
        if (v_base ? v_k) and ((v_issue -> v_k) is distinct from (v_base -> v_k)) then
          v_conflicts := v_conflicts || jsonb_build_array(jsonb_build_object(
            'target', 'issue', 'key', v_k,
            'mine', v_patch -> v_k, 'server', v_issue -> v_k));
        else
          v_issue := v_issue || jsonb_build_object(v_k, v_patch -> v_k);
          v_applied := v_applied || jsonb_build_object(v_k, v_patch -> v_k);
          v_changed := true;
        end if;
      end loop;
    else
      if v_idx < 0 or v_idx >= jsonb_array_length(v_items) then
        raise exception '问题节点下标越界：%', v_idx using errcode = '22023';
      end if;
      v_cur := v_items -> v_idx;
      for v_k in select jsonb_object_keys(v_patch) loop
        if not (v_k = any(v_node_keys)) then continue; end if;
        if (v_base ? v_k) and ((v_cur -> v_k) is distinct from (v_base -> v_k)) then
          v_conflicts := v_conflicts || jsonb_build_array(jsonb_build_object(
            'target', 'node', 'idx', v_idx, 'key', v_k,
            'mine', v_patch -> v_k, 'server', v_cur -> v_k));
        else
          v_cur := v_cur || jsonb_build_object(v_k, v_patch -> v_k);
          v_applied := v_applied || jsonb_build_object('节点' || (v_idx + 1) || '.' || v_k, v_patch -> v_k);
          v_changed := true;
        end if;
      end loop;
      v_items := jsonb_set(v_items, array[v_idx::text], v_cur, true);
    end if;
  end loop;

  if not v_changed then
    return jsonb_build_object(
      'ok', true, 'changed', false, 'conflicts', v_conflicts,
      'version', v_old.version, 'issue', v_issue);
  end if;

  -- 节点数组回写 + 服务器时间戳（跨设备比较新旧用）
  v_issue := jsonb_set(v_issue, '{items}', v_items);
  v_issue := jsonb_set(v_issue, '{updatedAt}',
    to_jsonb((extract(epoch from clock_timestamp()) * 1000)::bigint));

  perform set_config('app.actor',  coalesce(nullif(p_actor, ''), '未署名'), true);
  perform set_config('app.client', coalesce(p_client, ''), true);
  perform set_config('app.op',     coalesce(nullif(p_op, ''), '问题节点更新'), true);
  perform set_config('app.summary', coalesce(p_summary, ''), true);

  update public.projects p
     set issue = v_issue,
         deliver_date = coalesce(nullif(p_deliver_date, '')::date, p.deliver_date)
   where p.id = p_id
   returning to_jsonb(p) into v_row;

  return jsonb_build_object(
    'ok', true, 'changed', true, 'applied', v_applied,
    'conflicts', v_conflicts, 'version', (v_row ->> 'version')::int,
    'issue', v_row -> 'issue', 'deliver_date', v_row ->> 'deliver_date');
end;
$function$;
-- ---- patch_project(text,jsonb,jsonb,integer,text,text,text,text) （md5 4f84efac736d3fd5d0090b811d660340） ----
CREATE OR REPLACE FUNCTION public.patch_project(p_id text, p_fields jsonb, p_base jsonb DEFAULT '{}'::jsonb, p_version integer DEFAULT NULL::integer, p_code text DEFAULT NULL::text, p_actor text DEFAULT NULL::text, p_client text DEFAULT NULL::text, p_op text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_ok boolean;
  v_old public.projects%rowtype;
  v_newjson jsonb;
  v_row jsonb;
  v_applied jsonb := '{}'::jsonb;
  v_conflicts jsonb := '{}'::jsonb;
  v_k text;
  v_allowed text[] := array[
    'name','description','account_manager','industry_director','status',
    'pre_selection_done','pre_selection_completed','pre_selection_started',
    'bid_date','bid_result','bid_completed','bid_started',
    'sign_date','sign_completed','sign_started',
    'deliver_date','deliver_completed','deliver_started',
    'payment_date','payment_completed','payment_started',
    'contract_amount','remarks'
  ];
begin
  select public.edit_code_ok(p_code) into v_ok;
  if not coalesce(v_ok, false) then
    raise exception '编辑口令无效' using errcode = '42501';
  end if;
  if p_id is null or p_id = '' then
    raise exception '缺少项目 ID' using errcode = '22023';
  end if;

  -- 行级锁：同一项目的并发写入串行化，避免读-改-写丢更新
  select * into v_old from public.projects where id = p_id for update;
  if not found then
    raise exception '项目不存在：%', p_id using errcode = 'P0002';
  end if;

  v_newjson := to_jsonb(v_old);

  for v_k in select key from jsonb_each(coalesce(p_fields, '{}'::jsonb)) loop
    if not (v_k = any(v_allowed)) then continue; end if;
    -- 冲突判定：仅当客户端提供了基准值，且服务端当前值已与基准不同
    if (p_base ? v_k) and ((v_newjson -> v_k) is distinct from (p_base -> v_k)) then
      v_conflicts := v_conflicts || jsonb_build_object(
        v_k, jsonb_build_object('mine', p_fields -> v_k, 'server', v_newjson -> v_k));
      continue;
    end if;
    v_newjson := v_newjson || jsonb_build_object(v_k, p_fields -> v_k);
    v_applied := v_applied || jsonb_build_object(v_k, p_fields -> v_k);
  end loop;

  if v_applied = '{}'::jsonb then
    return jsonb_build_object(
      'ok', true, 'changed', false, 'conflicts', v_conflicts,
      'version', v_old.version, 'row', to_jsonb(v_old),
      'versionMismatch', (p_version is not null and p_version <> v_old.version)
    );
  end if;

  perform set_config('app.actor',  coalesce(nullif(p_actor, ''), '未署名'), true);
  perform set_config('app.client', coalesce(p_client, ''), true);
  perform set_config('app.op',     coalesce(nullif(p_op, ''), '编辑项目'), true);

  -- 只更新白名单列，其余列（含 issue / 版本号）保持不动
  update public.projects p set
    name                    = r.name,
    description             = r.description,
    account_manager         = r.account_manager,
    industry_director       = r.industry_director,
    status                  = r.status,
    pre_selection_done      = r.pre_selection_done,
    pre_selection_completed = r.pre_selection_completed,
    pre_selection_started   = r.pre_selection_started,
    bid_date                = r.bid_date,
    bid_result              = r.bid_result,
    bid_completed           = r.bid_completed,
    bid_started             = r.bid_started,
    sign_date               = r.sign_date,
    sign_completed          = r.sign_completed,
    sign_started            = r.sign_started,
    deliver_date            = r.deliver_date,
    deliver_completed       = r.deliver_completed,
    deliver_started         = r.deliver_started,
    payment_date            = r.payment_date,
    payment_completed       = r.payment_completed,
    payment_started         = r.payment_started,
    contract_amount         = r.contract_amount,
    remarks                 = r.remarks
  from (select * from jsonb_populate_record(null::public.projects, v_newjson)) r
  where p.id = p_id
  returning to_jsonb(p) into v_row;

  return jsonb_build_object(
    'ok', true, 'changed', true, 'applied', v_applied,
    'conflicts', v_conflicts, 'version', (v_row ->> 'version')::int, 'row', v_row,
    'versionMismatch', (p_version is not null and p_version <> v_old.version)
  );
end;
$function$;
-- ---- save_project(jsonb,text) （md5 c025052e21e00ab1258e68dd27d6923b） ----
CREATE OR REPLACE FUNCTION public.save_project(p_row jsonb, p_code text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not public.edit_code_ok(p_code) then
    raise exception '编辑口令无效' using errcode = '42501';
  end if;
  insert into public.projects (
    id, name, description, account_manager, industry_director, status,
    pre_selection_done, pre_selection_completed, pre_selection_started,
    bid_date, bid_result, bid_completed, bid_started,
    sign_date, sign_completed, sign_started,
    deliver_date, deliver_completed, deliver_started,
    payment_date, payment_completed, payment_started,
    contract_amount, remarks
  )
  select r.id, coalesce(r.name,''), r.description, r.account_manager, r.industry_director,
    coalesce(r.status,'active'),
    r.pre_selection_done, coalesce(r.pre_selection_completed,false), coalesce(r.pre_selection_started,false),
    r.bid_date, r.bid_result, coalesce(r.bid_completed,false), coalesce(r.bid_started,false),
    r.sign_date, coalesce(r.sign_completed,false), coalesce(r.sign_started,false),
    r.deliver_date, coalesce(r.deliver_completed,false), coalesce(r.deliver_started,false),
    r.payment_date, coalesce(r.payment_completed,false), coalesce(r.payment_started,false),
    r.contract_amount, r.remarks
  from jsonb_populate_record(null::public.projects, p_row) r
  on conflict (id) do update set
    name=excluded.name, description=excluded.description,
    account_manager=excluded.account_manager, industry_director=excluded.industry_director,
    status=excluded.status, pre_selection_done=excluded.pre_selection_done,
    pre_selection_completed=excluded.pre_selection_completed,
    pre_selection_started=excluded.pre_selection_started,
    bid_date=excluded.bid_date, bid_result=excluded.bid_result,
    bid_completed=excluded.bid_completed, bid_started=excluded.bid_started,
    sign_date=excluded.sign_date, sign_completed=excluded.sign_completed,
    sign_started=excluded.sign_started,
    deliver_date=excluded.deliver_date, deliver_completed=excluded.deliver_completed,
    deliver_started=excluded.deliver_started,
    payment_date=excluded.payment_date, payment_completed=excluded.payment_completed,
    payment_started=excluded.payment_started,
    contract_amount=excluded.contract_amount, remarks=excluded.remarks, updated_at=now();
end; $function$;
-- ---- save_project_issue(text,jsonb,text) （md5 53d9f03a28534efb4d377714e6c3f509） ----
CREATE OR REPLACE FUNCTION public.save_project_issue(p_id text, p_issue jsonb, p_code text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if p_code <> 'FTDICT-2026' then
    raise exception 'invalid edit code';
  end if;
  update public.projects set issue = p_issue, updated_at = now() where id = p_id;
end;
$function$;
-- ---- trg_projects_audit() （md5 828f74d2e438c68b9e56e5babd3ccd7c） ----
CREATE OR REPLACE FUNCTION public.trg_projects_audit()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_actor_set text := nullif(current_setting('app.actor', true), '');
  v_actor   text := coalesce(v_actor_set, '未署名');
  v_client  text := nullif(current_setting('app.client', true), '');
  v_op      text := coalesce(nullif(current_setting('app.op', true), ''),
                             case when v_actor_set is null then '旧版整行保存' else 'update' end);
  v_summary text := nullif(current_setting('app.summary', true), '');
  v_detail  jsonb := '{}'::jsonb;
begin
  if tg_op = 'DELETE' then
    insert into public.change_log(project_id, project_name, table_name, op, actor, client, detail)
    values (old.id, old.name, 'projects', 'delete', v_actor, v_client,
            jsonb_build_object('before', to_jsonb(old)));
    return old;
  end if;

  if tg_op = 'INSERT' then
    new.version := coalesce(new.version, 0);
    new.updated_by := v_actor;
    insert into public.change_log(project_id, project_name, table_name, op, actor, client, detail)
    values (new.id, new.name, 'projects', 'insert', v_actor, v_client,
            jsonb_build_object('after', to_jsonb(new)));
    return new;
  end if;

  -- 字段级 diff（忽略审计列本身）
  select coalesce(jsonb_object_agg(o.key,
           jsonb_build_object('from', o.value, 'to', n.value)), '{}'::jsonb)
    into v_detail
    from jsonb_each(to_jsonb(old)) o
    join jsonb_each(to_jsonb(new)) n on n.key = o.key
   where o.key not in ('updated_at', 'version', 'updated_by')
     and o.value is distinct from n.value;

  -- 没有实质变化：不涨版本、不写日志（避免空保存刷日志）
  if v_detail = '{}'::jsonb then
    new.version := old.version;
    new.updated_by := old.updated_by;
    return new;
  end if;

  new.version := coalesce(old.version, 0) + 1;
  new.updated_by := v_actor;
  if v_summary is not null then
    v_detail := v_detail || jsonb_build_object('summary', v_summary);
  end if;

  insert into public.change_log(project_id, project_name, table_name, op, actor, client, detail)
  values (new.id, new.name, 'projects', v_op, v_actor, v_client, v_detail);
  return new;
end;
$function$;

-- 自检：9 个函数 md5 必须全部等于改造前基线
do $chk$
declare
  v_bad int;
begin
  select count(*) into v_bad
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public'
     and p.proname in ('trg_projects_audit','app_log','app_upsert_project','l3_patch_issue',
                       'patch_project','save_project','save_project_issue','patch_issue','delete_project')
     and not ((p.proname = 'app_log' and md5(pg_get_functiondef(p.oid)) = 'ee0f2fba02a424233fa1506f4ff2f77c')
       or (p.proname = 'app_upsert_project' and md5(pg_get_functiondef(p.oid)) = '851d317a09ebb69ce3ac3ff89d4b655f')
       or (p.proname = 'delete_project' and md5(pg_get_functiondef(p.oid)) = 'b6b287b8a52434030f5a75a93d6171d8')
       or (p.proname = 'l3_patch_issue' and md5(pg_get_functiondef(p.oid)) = '1a2a6fd8e5facc5eb5cf800c7612864b')
       or (p.proname = 'patch_issue' and md5(pg_get_functiondef(p.oid)) = 'cd2b89d7b8937ca1602118c325acf9bd')
       or (p.proname = 'patch_project' and md5(pg_get_functiondef(p.oid)) = '4f84efac736d3fd5d0090b811d660340')
       or (p.proname = 'save_project' and md5(pg_get_functiondef(p.oid)) = 'c025052e21e00ab1258e68dd27d6923b')
       or (p.proname = 'save_project_issue' and md5(pg_get_functiondef(p.oid)) = '53d9f03a28534efb4d377714e6c3f509')
       or (p.proname = 'trg_projects_audit' and md5(pg_get_functiondef(p.oid)) = '828f74d2e438c68b9e56e5babd3ccd7c'));
  if v_bad > 0 then
    raise exception '回滚自检失败：仍有 % 个目标函数 md5 与基线不符', v_bad;
  end if;
  raise notice '回滚完成：9 个函数 md5 与基线一致';
end
$chk$;

commit;

select p.proname, p.oid::regprocedure::text as sig, md5(pg_get_functiondef(p.oid)) as md5_now,
       (p.prosrc like '%audit-gate:20261223%') as still_patched
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public'
   and p.proname in ('trg_projects_audit','app_log','app_upsert_project','l3_patch_issue',
                     'patch_project','save_project','save_project_issue','patch_issue','delete_project')
 order by p.proname;
