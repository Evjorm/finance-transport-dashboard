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
end; $function$
