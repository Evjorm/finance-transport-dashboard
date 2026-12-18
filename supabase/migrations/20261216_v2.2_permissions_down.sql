-- =====================================================================
-- v2.2 权限体系 down（按需回滚；不执行生产库，先在预发验证）
-- 只删除 v2.2 新增对象，不动 v2.1 软删除 / 周报列与旧 RPC
-- =====================================================================
begin;

drop function if exists public.l4_change_log(text, int, text);
drop function if exists public.l4_set_code(text, text, text);
drop function if exists public.l4_import_projects(jsonb, text);
drop function if exists public.l4_purge_deleted(text, int);
drop function if exists public.l4_restore_project(text, text, text, text);
drop function if exists public.l4_delete_project(text, text, text, text);
drop function if exists public.l3_save_weekly(jsonb, text);
drop function if exists public.l3_patch_issue(text, jsonb, date, text, text, text, text, text);
drop function if exists public.l3_save_issue(text, jsonb, text, text, text);
drop function if exists public.l3_patch_project(text, jsonb, jsonb, int, text, text, text, text);
drop function if exists public.l3_save_project(jsonb, text);
drop function if exists public.app_upsert_project(jsonb, text, text, text, text);
drop function if exists public.app_log(text, text, text, text, text, text, jsonb, text);
drop function if exists public.app_token_actor(text);
drop function if exists public.app_check_token(text, text);
drop function if exists public.verify_code(text, text, text);
drop function if exists public.app_hash_code(text);
drop function if exists public.app_tier_rank(text);

drop view if exists public.weekly_progress_public;
drop view if exists public.projects_public;

drop table if exists public.app_auth_attempt;
drop table if exists public.app_session;
drop table if exists public.app_config;

alter table if exists public.change_log drop column if exists actor_tier;

commit;

-- 回滚后前端处理（任一即可）：
--   1) 关闭开关「v2.2 权限层」→ 回到 v2.1「有口令即可写」旧路径（推荐，秒级）；
--   2) 或保留开关但不再使用 token：verify_code 不存在时前端自动回退 edit_code_ok（兼容模式，L3）。
