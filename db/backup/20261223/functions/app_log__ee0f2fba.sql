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
end $function$
