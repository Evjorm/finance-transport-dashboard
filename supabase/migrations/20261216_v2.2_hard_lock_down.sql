-- =====================================================================
-- v2.2 硬锁 down：恢复匿名读基表（写权限不恢复——v2.1 起写已收口到 RPC）
-- =====================================================================
begin;

grant select on public.projects         to anon, authenticated;
grant select on public.weekly_progress  to anon, authenticated;
grant select on public.change_log       to anon, authenticated;

commit;

-- 注意：本 down 只恢复到「可匿名读基表」，不会重新开放 insert/update/delete。
-- 如需完全回到 v2.1 之前的状态，请按 DBA 记录单独授权（不建议）。
