-- ============================================================
-- 20261223_01 UP：审计去重（触发器唯一写入者方案）
-- ------------------------------------------------------------
-- 背景（20261223 线上实测）：
--   trg_projects_audit() 是 v2.2 的审计引擎（算 diff / version+1 / updated_by / 写 change_log），
--   不是纯日志触发器；重复来自 app_upsert_project 与 l3_patch_issue 在触发器之外又调了 app_log。
--   且 INSERT … ON CONFLICT DO UPDATE 会先触发 BEFORE INSERT，产生同微秒幻影 insert 日志。
-- ------------------------------------------------------------
-- 本脚本只做三件事（其余函数一律不动）：
--   1) trg_projects_audit()：
--      a. 读 app.tier，三处 insert into change_log 全部补写 actor_tier；
--      b. BEFORE INSERT 分支：同 id 已存在时直接放行、不写 insert 日志（消除幻影行）。
--   2) app_upsert_project()：改为 set_config 写入 app.actor/client/tier/op/summary，删除 app_log 调用。
--   3) l3_patch_issue()：同上（tier 取自己的 v_tier）。
--   patch_project / save_project / save_project_issue / patch_issue / delete_project / app_log：不修改。
--   app_log 保留原样，仍可被其它路径调用，只是这两条路径不再调它。
-- ------------------------------------------------------------
-- 不改表结构、不改触发器定义、不删历史数据；只 CREATE OR REPLACE FUNCTION。
-- 幂等：以 audit-gate:20261223 标记判定，重复执行全部跳过。
-- 事务：整段 begin/commit，任一自检失败整段回滚。
-- 回滚：20261223_01_audit_dedup.down.sql（按备份原文还原 + md5 断言）
-- 凭据：本文件不含任何连接串或口令
-- ============================================================

begin;

do $mig$
declare
  c_marker constant text := 'audit-gate:20261223';

  -- 触发器：1) 声明 v_tier
  c_t1_old constant text := $s$  v_detail  jsonb := '{}'::jsonb;$s$;
  c_t1_new constant text := $s$  v_detail  jsonb := '{}'::jsonb;
  -- [audit-gate:20261223] 权限档位由 app.tier 会话变量带入，触发器统一写 actor_tier
  v_tier    text := nullif(current_setting('app.tier', true), '');$s$;

  -- 触发器：2) 三处列清单补 actor_tier
  c_t2_old constant text := $s$insert into public.change_log(project_id, project_name, table_name, op, actor, client, detail)$s$;
  c_t2_new constant text := $s$insert into public.change_log(project_id, project_name, table_name, op, actor, client, detail, actor_tier)$s$;

  -- 触发器：3) DELETE 分支取值补 v_tier
  c_t3_old constant text := $s$            jsonb_build_object('before', to_jsonb(old)));$s$;
  c_t3_new constant text := $s$            jsonb_build_object('before', to_jsonb(old)), v_tier);$s$;

  -- 触发器：4) INSERT 分支取值补 v_tier
  c_t4_old constant text := $s$            jsonb_build_object('after', to_jsonb(new)));$s$;
  c_t4_new constant text := $s$            jsonb_build_object('after', to_jsonb(new)), v_tier);$s$;

  -- 触发器：5) UPDATE 分支取值补 v_tier
  c_t5_old constant text := $s$  values (new.id, new.name, 'projects', v_op, v_actor, v_client, v_detail);$s$;
  c_t5_new constant text := $s$  values (new.id, new.name, 'projects', v_op, v_actor, v_client, v_detail, v_tier);$s$;

  -- 触发器：6) 幻影 insert 行抑制
  c_t6_old constant text := $s$  if tg_op = 'INSERT' then
    new.version := coalesce(new.version, 0);$s$;
  c_t6_new constant text := $s$  if tg_op = 'INSERT' then
    -- ON CONFLICT DO UPDATE 会先触发 BEFORE INSERT；同 id 已存在时该次最终走 UPDATE 分支，
    -- 这里直接放行、不写 insert 日志，避免同微秒出现幻影行（版本/updated_by 由 UPDATE 分支处理）
    if exists (select 1 from public.projects p where p.id = new.id) then
      return new;
    end if;
    new.version := coalesce(new.version, 0);$s$;

  -- app_upsert_project：去掉 app_log 调用
  c_u1_old constant text := $s$  perform public.app_log(v_id, v_row->>'name', 'projects', coalesce(p_op, '保存项目'),
                         p_actor, p_client, jsonb_build_object('summary', coalesce(p_op, '保存项目')), p_tier);$s$;
  c_u1_new constant text := $s$  -- [audit-gate:20261223] 不再调用 app_log：审计统一由 trg_projects_audit 产生（含 actor_tier）$s$;

  -- app_upsert_project：前置会话变量
  c_u2_old constant text := $s$  if v_id is null then
    raise exception '缺少项目 ID' using errcode = '22023';
  end if;$s$;
  c_u2_new constant text := $s$  if v_id is null then
    raise exception '缺少项目 ID' using errcode = '22023';
  end if;

  -- 审计上下文：让触发器写出 actor / client / actor_tier / op / summary
  perform set_config('app.actor',   coalesce(nullif(p_actor, ''), '未署名'), true);
  perform set_config('app.client',  coalesce(p_client, ''), true);
  perform set_config('app.tier',    coalesce(p_tier, ''), true);
  perform set_config('app.op',      coalesce(nullif(p_op, ''), '保存项目'), true);
  perform set_config('app.summary', coalesce(nullif(p_op, ''), '保存项目'), true);$s$;

  -- l3_patch_issue：去掉 app_log 调用
  c_l1_old constant text := $s$  perform public.app_log(p_id, v_row->>'name', 'projects', coalesce(p_op, '问题节点更新'),
                         v_actor, p_client,
                         jsonb_build_object('summary', coalesce(p_summary, p_op, '问题节点更新'),
                                            'conflicts', v_conf),
                         v_tier);$s$;
  c_l1_new constant text := $s$  -- [audit-gate:20261223] 不再调用 app_log：审计统一由 trg_projects_audit 产生（含 actor_tier）$s$;

  -- l3_patch_issue：前置会话变量（锚在 update 之前）
  c_l2_old constant text := $s$  update public.projects as t
     set issue = v_issue,$s$;
  c_l2_new constant text := $s$  -- 审计上下文：让触发器写出 actor / client / actor_tier / op / summary
  perform set_config('app.actor',   v_actor, true);
  perform set_config('app.client',  coalesce(p_client, ''), true);
  perform set_config('app.tier',    coalesce(v_tier, ''), true);
  perform set_config('app.op',      coalesce(nullif(p_op, ''), '问题节点更新'), true);
  perform set_config('app.summary',
    coalesce(p_summary, p_op, '问题节点更新')
    || case when jsonb_array_length(v_conf) > 0
            then '（冲突 ' || jsonb_array_length(v_conf) || ' 条）' else '' end, true);

  update public.projects as t
     set issue = v_issue,$s$;

  v_def  text;
  v_new  text;
  v_n    int;
  v_cnt  int;
  v_patched int := 0;
begin
  if current_user not in ('postgres', 'supabase_admin') then
    raise exception '需以函数属主执行（当前 %）', current_user;
  end if;

  ---------------------------------------------------------------
  -- 1) trg_projects_audit()
  ---------------------------------------------------------------
  select count(*) into v_cnt from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname = 'trg_projects_audit';
  if v_cnt <> 1 then
    raise exception 'trg_projects_audit 重载数 = %（预期 1）', v_cnt;
  end if;

  select pg_get_functiondef('public.trg_projects_audit()'::regprocedure) into v_def;
  v_def := replace(v_def, E'\r\n', E'\n');   -- 统一行尾，锚点不依赖原函数的 CRLF/LF
  if position(c_marker in v_def) > 0 then
    raise notice 'trg_projects_audit 已打补丁，跳过';
  else
    v_n := (length(v_def) - length(replace(v_def, c_t1_old, ''))) / length(c_t1_old);
    if v_n <> 1 then raise exception '触发 v_tier 声明锚点命中 % 次（预期 1）', v_n; end if;
    v_def := replace(v_def, c_t1_old, c_t1_new);

    v_n := (length(v_def) - length(replace(v_def, c_t2_old, ''))) / length(c_t2_old);
    if v_n <> 3 then raise exception '触发器 change_log 列清单锚点命中 % 次（预期 3）', v_n; end if;
    v_def := replace(v_def, c_t2_old, c_t2_new);

    v_n := (length(v_def) - length(replace(v_def, c_t3_old, ''))) / length(c_t3_old);
    if v_n <> 1 then raise exception 'DELETE 分支取值锚点命中 % 次（预期 1）', v_n; end if;
    v_def := replace(v_def, c_t3_old, c_t3_new);

    v_n := (length(v_def) - length(replace(v_def, c_t4_old, ''))) / length(c_t4_old);
    if v_n <> 1 then raise exception 'INSERT 分支取值锚点命中 % 次（预期 1）', v_n; end if;
    v_def := replace(v_def, c_t4_old, c_t4_new);

    v_n := (length(v_def) - length(replace(v_def, c_t5_old, ''))) / length(c_t5_old);
    if v_n <> 1 then raise exception 'UPDATE 分支取值锚点命中 % 次（预期 1）', v_n; end if;
    v_def := replace(v_def, c_t5_old, c_t5_new);

    v_n := (length(v_def) - length(replace(v_def, c_t6_old, ''))) / length(c_t6_old);
    if v_n <> 1 then raise exception 'INSERT 分支锚点命中 % 次（预期 1）', v_n; end if;
    v_def := replace(v_def, c_t6_old, c_t6_new);

    v_n := (length(v_def) - length(replace(v_def, c_marker, ''))) / length(c_marker);
    if v_n <> 1 then raise exception '触发器补丁标记出现 % 次（预期 1）', v_n; end if;

    execute v_def;
    v_patched := v_patched + 1;
    raise notice '已更新 trg_projects_audit()';
  end if;

  ---------------------------------------------------------------
  -- 2) app_upsert_project(jsonb,text,text,text,text)
  ---------------------------------------------------------------
  select count(*) into v_cnt from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname = 'app_upsert_project';
  if v_cnt <> 1 then
    raise exception 'app_upsert_project 重载数 = %（预期 1）', v_cnt;
  end if;

  select pg_get_functiondef('public.app_upsert_project(jsonb,text,text,text,text)'::regprocedure) into v_def;
  v_def := replace(v_def, E'\r\n', E'\n');   -- 统一行尾，锚点不依赖原函数的 CRLF/LF
  if position(c_marker in v_def) > 0 then
    raise notice 'app_upsert_project 已打补丁，跳过';
  else
    v_n := (length(v_def) - length(replace(v_def, c_u1_old, ''))) / length(c_u1_old);
    if v_n <> 1 then raise exception 'app_upsert_project 的 app_log 调用锚点命中 % 次（预期 1）', v_n; end if;
    v_def := replace(v_def, c_u1_old, c_u1_new);

    v_n := (length(v_def) - length(replace(v_def, c_u2_old, ''))) / length(c_u2_old);
    if v_n <> 1 then raise exception 'app_upsert_project 的前置锚点命中 % 次（预期 1）', v_n; end if;
    v_def := replace(v_def, c_u2_old, c_u2_new);

    v_n := (length(v_def) - length(replace(v_def, c_marker, ''))) / length(c_marker);
    if v_n <> 1 then raise exception 'app_upsert_project 标记出现 % 次（预期 1）', v_n; end if;

    execute v_def;
    v_patched := v_patched + 1;
    raise notice '已更新 app_upsert_project(...)';
  end if;

  ---------------------------------------------------------------
  -- 3) l3_patch_issue(text,jsonb,date,text,text,text,text,text)
  ---------------------------------------------------------------
  select count(*) into v_cnt from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname = 'l3_patch_issue';
  if v_cnt <> 1 then
    raise exception 'l3_patch_issue 重载数 = %（预期 1）', v_cnt;
  end if;

  select pg_get_functiondef('public.l3_patch_issue(text,jsonb,date,text,text,text,text,text)'::regprocedure) into v_def;
  v_def := replace(v_def, E'\r\n', E'\n');   -- 统一行尾，锚点不依赖原函数的 CRLF/LF
  if position(c_marker in v_def) > 0 then
    raise notice 'l3_patch_issue 已打补丁，跳过';
  else
    v_n := (length(v_def) - length(replace(v_def, c_l1_old, ''))) / length(c_l1_old);
    if v_n <> 1 then raise exception 'l3_patch_issue 的 app_log 调用锚点命中 % 次（预期 1）', v_n; end if;
    v_def := replace(v_def, c_l1_old, c_l1_new);

    v_n := (length(v_def) - length(replace(v_def, c_l2_old, ''))) / length(c_l2_old);
    if v_n <> 1 then raise exception 'l3_patch_issue 的前置锚点命中 % 次（预期 1）', v_n; end if;
    v_def := replace(v_def, c_l2_old, c_l2_new);

    v_n := (length(v_def) - length(replace(v_def, c_marker, ''))) / length(c_marker);
    if v_n <> 1 then raise exception 'l3_patch_issue 标记出现 % 次（预期 1）', v_n; end if;

    execute v_def;
    v_patched := v_patched + 1;
    raise notice '已更新 l3_patch_issue(...)';
  end if;

  ---------------------------------------------------------------
  -- 收尾自检
  ---------------------------------------------------------------
  select count(*) into v_cnt
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname = 'trg_projects_audit'
     and (length(p.prosrc) - length(replace(p.prosrc, 'detail, actor_tier)', ''))) / length('detail, actor_tier)') = 3;
  if v_cnt <> 1 then
    raise exception '自检失败：触发器三处 insert 未全部补上 actor_tier';
  end if;

  select count(*) into v_cnt
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname = 'trg_projects_audit'
     and p.prosrc like '%p.id = new.id%';
  if v_cnt <> 1 then
    raise exception '自检失败：触发器缺少幻影 insert 行抑制';
  end if;

  select count(*) into v_cnt
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public'
     and p.proname in ('app_upsert_project', 'l3_patch_issue')
     and p.prosrc like '%public.app_log(%';
  if v_cnt <> 0 then
    raise exception '自检失败：仍有 % 个函数调用 app_log', v_cnt;
  end if;

  select count(*) into v_cnt
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public'
     and p.proname in ('app_upsert_project', 'l3_patch_issue')
     and p.prosrc like '%app.tier%';
  if v_cnt <> 2 then
    raise exception '自检失败：set_config(app.tier) 未全部就位（命中 % / 2）', v_cnt;
  end if;

  -- 未改动的函数必须保持原 md5
  select count(*) into v_cnt
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public'
     and ((p.proname = 'app_log'                and md5(pg_get_functiondef(p.oid)) = 'ee0f2fba02a424233fa1506f4ff2f77c')
       or (p.proname = 'patch_project'          and md5(pg_get_functiondef(p.oid)) = '4f84efac736d3fd5d0090b811d660340')
       or (p.proname = 'save_project'           and md5(pg_get_functiondef(p.oid)) = 'c025052e21e00ab1258e68dd27d6923b')
       or (p.proname = 'save_project_issue'     and md5(pg_get_functiondef(p.oid)) = '53d9f03a28534efb4d377714e6c3f509')
       or (p.proname = 'patch_issue'            and md5(pg_get_functiondef(p.oid)) = 'cd2b89d7b8937ca1602118c325acf9bd')
       or (p.proname = 'delete_project'         and md5(pg_get_functiondef(p.oid)) = 'b6b287b8a52434030f5a75a93d6171d8'));
  if v_cnt <> 6 then
    raise exception '自检失败：本不该改动的函数 md5 发生变化（命中 % / 6）', v_cnt;
  end if;

  raise notice '迁移完成：本次更新 % 个函数；其余 6 个函数 md5 未变', v_patched;
end
$mig$;

commit;

-- 执行后核对（只读）
select p.proname, p.oid::regprocedure::text as sig, md5(pg_get_functiondef(p.oid)) as md5_after,
       (p.prosrc like '%audit-gate:20261223%') as patched,
       (p.prosrc like '%actor_tier%') as has_actor_tier,
       (p.prosrc like '%public.app_log(%') as calls_app_log
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public'
   and p.proname in ('trg_projects_audit','app_upsert_project','l3_patch_issue',
                     'app_log','patch_project','save_project','save_project_issue','patch_issue','delete_project')
 order by p.proname;
