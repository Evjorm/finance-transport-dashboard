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
$function$
