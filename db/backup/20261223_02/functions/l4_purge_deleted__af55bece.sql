CREATE OR REPLACE FUNCTION public.l4_purge_deleted(p_token text, p_days integer DEFAULT 30)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
end $function$
