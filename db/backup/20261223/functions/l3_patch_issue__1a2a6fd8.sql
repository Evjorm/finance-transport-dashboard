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
end $function$
