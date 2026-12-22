-- ============================================================
-- 20261222_01 DOWN：撤销「静默闸门」，把两个函数还原成迁移前的定义
-- ------------------------------------------------------------
-- 原理：up 只注入了两个固定文本块（常量与 up 完全一致），down 按同一常量做
--       精确字符串剥离 → 函数体逐字节还原，不依赖备份表、不依赖人工记忆源码。
-- 影响：只改函数体；change_log 结构与数据、触发器的名称/事件/绑定关系全部不动。
-- 幂等：未注入过（找不到标记）时只提示跳过。
-- 事务：整段 begin/commit，失败全部回滚。
-- 前置：记录 up 之前 inspect.sql 得到的 function_md5_before，down 后逐一比对。
-- 状态：仓库当前无数据库连接与凭据，本脚本【未执行】。
-- ============================================================

begin;

do $mig$
declare
  c_marker constant text := 'audit-gate:20261222';
  c_guard  constant text :=
    E'\n  -- [audit-gate:20261222] 新路径 app_log 已在同一事务记账时静默，避免重复写 change_log'
    || E'\n  if current_setting(''app.log_silent'', true) = ''1'' then'
    || E'\n    return null;'
    || E'\n  end if;';
  c_flag   constant text :=
    E'  -- [audit-gate:20261222] 新路径记账信号，仅本事务有效（提交/回滚自动失效）\n'
    || E'  perform set_config(''app.log_silent'', ''1'', true);\n';

  v_fn     oid[];
  v_tg     text[];
  v_def    text;
  v_hits   int;
  v_fixed  int := 0;
  i        int;
begin
  if current_user not in ('postgres', 'supabase_admin') then
    raise warning '当前执行角色为 %，CREATE OR REPLACE FUNCTION 需要函数属主权限；若报权限错误请改用 postgres 执行', current_user;
  end if;

  -- ========== 1) 还原审计触发器函数 ==========
  select coalesce(array_agg(t.tgname order by t.tgname), '{}'),
         coalesce(array_agg(p.oid  order by t.tgname), '{}')
    into v_tg, v_fn
    from pg_trigger t
    join pg_proc p on p.oid = t.tgfoid
   where t.tgrelid = 'public.projects'::regclass
     and not t.tgisinternal;

  for i in 1 .. coalesce(array_length(v_fn, 1), 0) loop
    v_def := pg_get_functiondef(v_fn[i]);
    if position(c_marker in v_def) = 0 then
      continue;
    end if;

    v_def := replace(v_def, c_guard, '');
    if position(c_marker in v_def) > 0 then
      raise exception '函数 % 中仍有未识别的 audit-gate 标记，拒绝半还原（可能是 up 脚本被手工改动过）',
        v_fn[i]::regprocedure;
    end if;

    execute v_def;
    v_fixed := v_fixed + 1;
    raise notice '已还原触发器 % → %', v_tg[i], v_fn[i]::regprocedure;
  end loop;

  -- ========== 2) 还原 app_log ==========
  select coalesce(array_agg(p.oid order by p.oid), '{}')
    into v_fn
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public'
     and p.proname = 'app_log';

  for i in 1 .. coalesce(array_length(v_fn, 1), 0) loop
    v_def := pg_get_functiondef(v_fn[i]);
    if position(c_marker in v_def) = 0 then
      continue;
    end if;

    v_def := replace(v_def, c_flag, '');
    if position(c_marker in v_def) > 0 then
      raise exception 'app_log 重载 % 中仍有未识别的 audit-gate 标记，拒绝半还原', v_fn[i]::regprocedure;
    end if;

    execute v_def;
    v_fixed := v_fixed + 1;
    raise notice '已还原 app_log：%', v_fn[i]::regprocedure;
  end loop;

  -- ========== 3) 自检：全库不得再残留本次标记 ==========
  select count(*) into v_hits
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public'
     and p.prosrc like '%' || c_marker || '%';
  if v_hits > 0 then
    raise exception '回滚自检失败：public 下仍有 % 个函数残留 audit-gate 标记', v_hits;
  end if;

  raise notice '回滚完成：本次还原 % 处；change_log 数据未触碰', v_fixed;
end
$mig$;

commit;

-- 回滚后核对（只读）：function_md5_after 必须等于迁移前 inspect.sql 记录的 function_md5_before
select t.tgname                              as trigger_name,
       p.oid::regprocedure::text             as trigger_function,
       (p.prosrc like '%audit-gate:20261222%') as still_patched,
       md5(pg_get_functiondef(p.oid))         as function_md5_after
  from pg_trigger t
  join pg_proc p on p.oid = t.tgfoid
 where t.tgrelid = 'public.projects'::regclass
   and not t.tgisinternal
 order by t.tgname;

select p.oid::regprocedure::text              as app_log_signature,
       (p.prosrc like '%app.log_silent%')      as still_patched,
       md5(pg_get_functiondef(p.oid))          as function_md5_after
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public'
   and p.proname = 'app_log';
