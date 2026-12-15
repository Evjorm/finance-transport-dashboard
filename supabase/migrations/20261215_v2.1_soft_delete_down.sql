-- =====================================================================
-- v2.1 软删除（down / 回滚）
-- 注意：DROP COLUMN 会永久丢失删除标记，已软删除的项目将重新出现在看板里
-- 执行前务必先做全量备份（看板「🔌 后端 → 全量 JSON 备份」或 pg_dump）
-- =====================================================================

begin;

drop function if exists public.delete_project(text, text, text, text);

drop index if exists public.idx_projects_deleted_at;

alter table public.projects drop column if exists deleted_client;
alter table public.projects drop column if exists deleted_by;
alter table public.projects drop column if exists deleted_at;

commit;
