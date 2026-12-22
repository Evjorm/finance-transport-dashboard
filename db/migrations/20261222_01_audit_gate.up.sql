-- ============================================================
-- 20261222_01 UP：public.projects 历史审计触发器「静默闸门」（方案 A 修正版）
-- ------------------------------------------------------------
-- 线上实测（inspect.sql，20261222）：
--   触发器 trg_projects_audit → 函数 public.trg_projects_audit()
--   BEFORE INSERT OR DELETE OR UPDATE FOR EACH ROW，is_deferrable=false，
--   is_initially_deferred=false，is_constraint_trigger=false → 立即触发器
--   同表另有 trg_projects_updated_at → public.set_updated_at()（维护 updated_at，本迁移不动它）
-- ------------------------------------------------------------
-- 因为审计触发器是「立即 BEFORE」，它在写 projects 的语句内就触发，早于 RPC 里随后调用的
-- app_log；所以只在 app_log 里打标记（原始方案 A 写法）拦不住重复写。本版按实测结论做了两处修正：
--   修正 1（必须）：闸门不能用 return null。BEFORE ROW 触发器返回 null 会「取消该行写入」，
--                  等于把真实的 INSERT/UPDATE/DELETE 吞掉。改为按 TG_OP 返回 old/new。
--   修正 2（必须）：标记前移。把 set_config 注入写 projects 的 RPC 函数体开头（BEGIN 之后、
--                  任何写库语句之前），让 BEFORE 触发器触发时标记已就位；app_log 内仍保留同一行
--                  标记（幂等、无害，作为兜底与语义声明）。
-- ------------------------------------------------------------
-- 改动范围（仅函数体，无表结构、无触发器重建、无数据变更）：
--   1) public.trg_projects_audit()：BEGIN 之后注入闸门
--        if current_setting('app.log_silent', true) = '1' then
--          if tg_op = 'DELETE' then return old; else return new; end if;
--        end if;
--      —— 未打标时行为与现状完全一致（直写基表仍会被审计）
--   2) public.app_log(…)：写 change_log 之前注入 perform set_config('app.log_silent','1',true)
--   3) 写 projects 且「确认会记账」的函数开头注入同一行 set_config。20261222 实测：
--        app_upsert_project(...)  writes_projects=true / calls_app_log=true  → 注入
--        l3_patch_issue(...)      writes_projects=true / calls_app_log=true  → 注入
--        delete_project(...)      writes_projects=true / calls_app_log=false → 明确不注入
--                                 （它不记账，注入会把它变盲区；保持由触发器审计即可）
--        save_project / save_project_issue / patch_project / patch_issue 的 calls_app_log 为 false，
--        但可能是委派给 app_upsert_project（那样已被间接覆盖）。默认不注入：宁可留重复，也不造盲区。
--        若 V1 在 patch_project 路径上仍看到 2 条，再按执行手册 §7 风险 1 的判据把它补进 c_target。
-- ------------------------------------------------------------
-- 「审计无盲区」的契约前提：被前移标记覆盖的函数，只要写了 projects 就必须记账。
-- 本脚本只注入「已实测确认会记账」的两个函数（见上面 c_target）。
-- ------------------------------------------------------------
-- 幂等：以标记 audit-gate:20261222 判定，重复执行只跳过不重复注入
-- 事务：整段包在 begin/commit，任一步失败全部回滚
-- 权限：需以函数属主执行（Supabase 内通常是 postgres / supabase_admin），
--       不能也不得用 anon key 或 REST 接口执行本脚本
-- 回滚：同目录 20261222_01_audit_gate.down.sql（按同一常量剥离，函数定义字节级还原）
-- 状态：仓库当前无数据库连接与凭据，本脚本【未执行】，尚未在预发/线上运行过
-- ============================================================

begin;

do $mig$
declare
  c_marker constant text := 'audit-gate:20261222';
  -- 闸门：BEFORE 触发器必须返回行，return null 会取消真实写入（20261222 按实测修正）
  c_guard  constant text :=
    E'\n  -- [audit-gate:20261222] 新路径已记账时静默；BEFORE 触发器只能返回 old/new，不能 return null'
    || E'\n  if current_setting(''app.log_silent'', true) = ''1'' then'
    || E'\n    if tg_op = ''DELETE'' then'
    || E'\n      return old;'
    || E'\n    else'
    || E'\n      return new;'
    || E'\n    end if;'
    || E'\n  end if;';
  -- 记账标记（app_log 内 + 写 projects 的 RPC 开头共用同一字面量，down 据此剥离）
  c_flag   constant text :=
    E'  -- [audit-gate:20261222] 新路径记账信号，仅本事务有效（提交/回滚自动失效）\n'
    || E'  perform set_config(''app.log_silent'', ''1'', true);\n';
  -- 前移标记名单：只放「已实测 writes_projects=true 且 calls_app_log=true」的函数。
  -- 20261222 实测：app_upsert_project、l3_patch_issue 命中；
  -- delete_project 写 projects 但不记账 → 故意排除（注入会把它变成审计盲区）。
  c_target constant text[] := array['app_upsert_project', 'l3_patch_issue'];

  v_fn        oid[];
  v_tg        text[];
  v_all_names text;
  v_def       text;
  v_lang      text;
  v_tag_pos   int;
  v_begin_off int;
  v_pos       int;
  v_anchor    int;
  v_scan      int;
  v_line      int;
  v_hits      int;
  v_patched   int := 0;
  v_skipped   int := 0;
  v_target_ok int := 0;
  v_check     int;
  i           int;
  j           int;
begin
  if current_user not in ('postgres', 'supabase_admin') then
    raise warning '当前执行角色为 %，CREATE OR REPLACE FUNCTION 需要函数属主权限；若报权限错误请改用 postgres 执行', current_user;
  end if;

  -- ========== 第 1 步：给 projects 上写 change_log 的审计触发器函数装闸门 ==========
  select coalesce(array_agg(t.tgname order by t.tgname), '{}'),
         coalesce(array_agg(p.oid  order by t.tgname), '{}')
    into v_tg, v_fn
    from pg_trigger t
    join pg_proc p on p.oid = t.tgfoid
   where t.tgrelid = 'public.projects'::regclass
     and not t.tgisinternal
     and p.prosrc ilike '%change_log%';

  if coalesce(array_length(v_fn, 1), 0) = 0 then
    select string_agg(t.tgname || ' -> ' || p.oid::regprocedure::text, '; ')
      into v_all_names
      from pg_trigger t
      join pg_proc p on p.oid = t.tgfoid
     where t.tgrelid = 'public.projects'::regclass
       and not t.tgisinternal;
    raise exception '未找到写 change_log 的审计触发器函数。projects 上的非内部触发器为：%（如与预期不符，请先人工核对后调整本脚本的筛选条件）',
      coalesce(v_all_names, '（无）');
  end if;

  for i in 1 .. coalesce(array_length(v_fn, 1), 0) loop
    select pg_get_functiondef(v_fn[i]), l.lanname
      into v_def, v_lang
      from pg_proc p join pg_language l on l.oid = p.prolang
     where p.oid = v_fn[i];

    if position(c_marker in v_def) > 0 then
      raise notice '跳过（已注入过闸门）：触发器 % → %', v_tg[i], v_fn[i]::regprocedure;
      v_skipped := v_skipped + 1;
      continue;
    end if;

    if v_lang <> 'plpgsql' then
      raise exception '触发器 % 的函数 % 语言为 %，非 plpgsql，无法安全注入闸门；请改为人工改写该函数',
        v_tg[i], v_fn[i]::regprocedure, v_lang;
    end if;

    v_tag_pos := position('$function$' in v_def);
    if v_tag_pos = 0 then
      raise exception '无法定位函数 % 的函数体边界（pg_get_functiondef 未返回 $function$）', v_fn[i]::regprocedure;
    end if;

    -- 在函数体内定位「整词 BEGIN」（跳过 V_BEGIN 之类标识符或注释里的子串，避免插错位置）
    v_begin_off := 0;
    v_scan := v_tag_pos + 10;
    loop
      v_pos := position('BEGIN' in upper(substr(v_def, v_scan)));
      exit when v_pos = 0;
      v_pos := v_scan + v_pos - 1;                                   -- 绝对位置
      if (v_pos = 1 or substr(v_def, v_pos - 1, 1) !~ '[A-Za-z0-9_]')
         and substr(v_def, v_pos + 5, 1) !~ '[A-Za-z0-9_]' then
        v_begin_off := v_pos;
        exit;
      end if;
      v_scan := v_pos + 5;
    end loop;
    if v_begin_off = 0 then
      raise exception '函数 % 中未找到 BEGIN，拒绝盲改', v_fn[i]::regprocedure;
    end if;

    v_pos  := v_begin_off;                           -- 指向 BEGIN 首字符
    v_def  := overlay(v_def placing c_guard from v_pos + 5 for 0);

    v_hits := (length(v_def) - length(replace(v_def, c_marker, ''))) / length(c_marker);
    if v_hits <> 1 then
      raise exception '函数 % 注入后标记出现 % 次（应为 1 次），已中止', v_fn[i]::regprocedure, v_hits;
    end if;

    execute v_def;
    v_patched := v_patched + 1;
    raise notice '已注入闸门：触发器 % → %', v_tg[i], v_fn[i]::regprocedure;
  end loop;

  -- ========== 第 2 步：app_log 在写 change_log 前打事务级标记（原始方案 A 的落点，保留） ==========
  select coalesce(array_agg(p.oid order by p.oid), '{}')
    into v_fn
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public'
     and p.proname = 'app_log';

  if coalesce(array_length(v_fn, 1), 0) = 0 then
    raise exception '未找到 public.app_log。请先确认 RPC 内的审计函数名（可用 inspect.sql 1.4 查 public 下含 change_log 的函数）后调整本脚本';
  end if;

  for i in 1 .. coalesce(array_length(v_fn, 1), 0) loop
    select pg_get_functiondef(v_fn[i]), l.lanname
      into v_def, v_lang
      from pg_proc p join pg_language l on l.oid = p.prolang
     where p.oid = v_fn[i];

    if position(c_marker in v_def) > 0 then
      raise notice '跳过（已注入过标记）：%', v_fn[i]::regprocedure;
      v_skipped := v_skipped + 1;
      continue;
    end if;

    if v_lang <> 'plpgsql' then
      raise exception 'app_log 重载 % 语言为 %，非 plpgsql，无法安全注入标记', v_fn[i]::regprocedure, v_lang;
    end if;

    v_anchor := position('change_log' in lower(v_def));
    if v_anchor = 0 then
      raise notice '跳过（该重载不直接写 change_log）：%', v_fn[i]::regprocedure;
      v_skipped := v_skipped + 1;
      continue;
    end if;

    -- 从 change_log 位置向前找最近的 insert 关键字（整词）
    v_line := 0;
    v_scan := v_anchor;
    while v_scan > 6 loop
      v_scan := v_scan - 1;
      if lower(substr(v_def, v_scan, 6)) = 'insert'
         and (v_scan = 1 or substr(v_def, v_scan - 1, 1) !~ '[a-z0-9_]') then
        v_line := v_scan;
        exit;
      end if;
    end loop;
    if v_line = 0 then
      raise exception 'app_log 重载 % 中未能定位 change_log 写入语句的起点，拒绝盲改', v_fn[i]::regprocedure;
    end if;

    while v_line > 1 and substr(v_def, v_line - 1, 1) <> E'\n' loop
      v_line := v_line - 1;
    end loop;

    v_def  := overlay(v_def placing c_flag from v_line for 0);

    v_hits := (length(v_def) - length(replace(v_def, c_marker, ''))) / length(c_marker);
    if v_hits <> 1 then
      raise exception 'app_log 重载 % 注入后标记出现 % 次（应为 1 次），已中止', v_fn[i]::regprocedure, v_hits;
    end if;

    execute v_def;
    v_patched := v_patched + 1;
    raise notice '已注入记账标记：%', v_fn[i]::regprocedure;
  end loop;

  -- ========== 第 3 步：标记前移——写 projects 的 RPC 在 BEGIN 之后立即打标 ==========
  for i in 1 .. coalesce(array_length(c_target, 1), 0) loop
    select coalesce(array_agg(p.oid order by p.oid), '{}')
      into v_fn
      from pg_proc p
      join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public'
       and p.proname::text = c_target[i];

    if coalesce(array_length(v_fn, 1), 0) = 0 then
      raise notice '目标 RPC 不存在，跳过：%', c_target[i];
      v_skipped := v_skipped + 1;
      continue;
    end if;

    for j in 1 .. array_length(v_fn, 1) loop
      select pg_get_functiondef(v_fn[j]), l.lanname
        into v_def, v_lang
        from pg_proc p join pg_language l on l.oid = p.prolang
       where p.oid = v_fn[j];

      if position(c_marker in v_def) > 0 then
        raise notice '跳过（已前移标记）：%', v_fn[j]::regprocedure;
        v_skipped := v_skipped + 1;
        continue;
      end if;

      if v_lang <> 'plpgsql' then
        raise exception 'RPC % 语言为 %，非 plpgsql，无法注入前移标记', v_fn[j]::regprocedure, v_lang;
      end if;

      v_tag_pos := position('$function$' in v_def);
      if v_tag_pos = 0 then
        raise exception '无法定位 % 的函数体边界，拒绝盲改', v_fn[j]::regprocedure;
      end if;

      -- 同样按「整词 BEGIN」定位插入点
      v_begin_off := 0;
      v_scan := v_tag_pos + 10;
      loop
        v_pos := position('BEGIN' in upper(substr(v_def, v_scan)));
        exit when v_pos = 0;
        v_pos := v_scan + v_pos - 1;
        if (v_pos = 1 or substr(v_def, v_pos - 1, 1) !~ '[A-Za-z0-9_]')
           and substr(v_def, v_pos + 5, 1) !~ '[A-Za-z0-9_]' then
          v_begin_off := v_pos;
          exit;
        end if;
        v_scan := v_pos + 5;
      end loop;
      if v_begin_off = 0 then
        raise exception '函数 % 中未找到 BEGIN，拒绝盲改', v_fn[j]::regprocedure;
      end if;

      v_pos := v_begin_off;
      v_def := overlay(v_def placing c_flag from v_pos + 5 for 0);

      v_hits := (length(v_def) - length(replace(v_def, c_marker, ''))) / length(c_marker);
      if v_hits <> 1 then
        raise exception 'RPC % 注入后标记出现 % 次（应为 1 次），已中止', v_fn[j]::regprocedure, v_hits;
      end if;

      execute v_def;
      v_patched := v_patched + 1;
      v_target_ok := v_target_ok + 1;
      raise notice '已前移标记：%', v_fn[j]::regprocedure;
    end loop;
  end loop;

  -- ========== 第 4 步：收尾自检（不通过则整段回滚） ==========
  select count(*) into v_check
    from pg_trigger t
    join pg_proc p on p.oid = t.tgfoid
   where t.tgrelid = 'public.projects'::regclass
     and not t.tgisinternal
     and p.prosrc like '%' || c_marker || '%';
  if v_check = 0 then
    raise exception '自检失败：projects 上没有任何审计触发器函数带上静默闸门';
  end if;

  select count(*) into v_check
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public'
     and p.proname = 'app_log'
     and p.prosrc like '%app.log_silent%';
  if v_check = 0 then
    raise exception '自检失败：app_log 未打上 app.log_silent 标记';
  end if;

  select count(*) into v_check
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public'
     and p.proname::text = any (c_target)
     and p.prosrc like '%app.log_silent%';
  if v_check = 0 then
    raise exception '自检失败：没有任何写 projects 的 RPC 被打上前移标记；立即 BEFORE 触发器下本方案必然无效';
  end if;

  raise notice '迁移完成：本次注入 % 处（其中前移标记覆盖 RPC % 个），跳过 % 处；change_log 结构与数据未改动',
    v_patched, v_target_ok, v_skipped;
end
$mig$;

commit;

-- 执行后立即核对（只读）：闸门、app_log 标记、RPC 前移标记三处都应就位
select t.tgname                                          as trigger_name,
       p.oid::regprocedure::text                         as trigger_function,
       (p.prosrc like '%audit-gate:20261222%')            as has_gate,
       (p.prosrc like '%return old;%')                    as returns_old_for_delete,
       md5(pg_get_functiondef(p.oid))                    as function_md5_after
  from pg_trigger t
  join pg_proc p on p.oid = t.tgfoid
 where t.tgrelid = 'public.projects'::regclass
   and not t.tgisinternal
 order by t.tgname;

select p.oid::regprocedure::text                          as function_signature,
       (p.prosrc like '%app.log_silent%')                 as has_flag,
       md5(pg_get_functiondef(p.oid))                    as function_md5_after
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public'
   and (p.proname = 'app_log' or p.proname::text in ('app_upsert_project', 'l3_patch_issue'))
 order by p.proname;
