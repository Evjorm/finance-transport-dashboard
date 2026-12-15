-- =====================================================================
-- v2.1 软删除回收站（down / 回滚）
-- 只撤销回收站 RPC，不回滚 deleted_at（如需一并回滚，按顺序执行 soft_delete_down）
-- 回滚后：前端「回收站」入口仍可打开，但恢复/云端清理会因函数不存在而失败
-- =====================================================================

begin;

drop function if exists public.purge_deleted_projects(text, integer);
drop function if exists public.restore_project(text, text, text, text);

commit;
