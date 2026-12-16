-- =====================================================================
-- v2.2 硬锁（可选，灰度通过后再执行；不执行则前端口径已足够、但安全边界较弱）
-- 目标：
--   1) 匿名/登录用户不能直接写基表，只能经 RPC（RPC 内部校验 tier + 留痕）
--   2) 匿名 select 只能读视图（视图过滤 deleted_at）
--   3) change_log 只经 L4 RPC 读取
-- 前置：必须先执行 20261216_v2.2_permissions.sql（视图与 RPC 已就绪）
-- 回滚：20261216_v2.2_hard_lock_down.sql
-- =====================================================================
begin;

-- 写：仅 RPC（security definer）可写
revoke insert, update, delete on public.projects        from anon, authenticated;
revoke insert, update, delete on public.weekly_progress from anon, authenticated;

-- 读：基表收回，改读视图（已过滤 deleted_at）
revoke select on public.projects        from anon, authenticated;
revoke select on public.weekly_progress from anon, authenticated;
grant  select on public.projects_public to anon, authenticated;
grant  select on public.weekly_progress_public to anon, authenticated;

-- 审计日志不再匿名单表读取（只经 l4_change_log）
revoke all on public.change_log from anon, authenticated;

commit;

-- 说明：
--   * v2.1 已把云端写入收口到 RPC，这里只是把「直连写」彻底关掉；
--   * 若旧路径仍需前端直查 projects（capabilityLayer 关闭），请勿执行本脚本，
--     或执行后把前端开关打开（前端会改读 projects_public / weekly_progress_public）。
