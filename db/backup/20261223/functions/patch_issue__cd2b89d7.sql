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
$function$
