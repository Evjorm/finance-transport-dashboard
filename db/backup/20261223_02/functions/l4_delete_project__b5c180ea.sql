CREATE OR REPLACE FUNCTION public.l4_delete_project(p_id text, p_token text, p_actor text DEFAULT NULL::text, p_client text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_tier  text;
  v_actor text;
  v_row   jsonb;
begin
  v_tier  := public.app_check_token(p_token, 'L4');
  v_actor := coalesce(nullif(p_actor, ''), public.app_token_actor(p_token), '未署名');
  update public.projects as t
     set deleted_at = now(), deleted_by = v_actor, deleted_client = p_client
   where id = p_id and deleted_at is null
   returning to_jsonb(t) into v_row;
  if v_row is null then
    return jsonb_build_object('deleted', false, 'id', p_id);
  end if;
  perform public.app_log(p_id, v_row->>'name', 'projects', '删除项目',
                         v_actor, p_client, jsonb_build_object('summary', '删除项目（进入 30 天回收站）'), v_tier);
  return jsonb_build_object('deleted', true, 'id', p_id, 'deleted_at', v_row->'deleted_at');
end $function$
