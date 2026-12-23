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
$function$
