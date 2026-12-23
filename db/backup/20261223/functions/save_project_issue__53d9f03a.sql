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
$function$
