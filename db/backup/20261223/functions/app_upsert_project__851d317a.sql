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
end $function$
