-- =====================================================================
-- v2.1 周报真保存（down / 回滚）
-- DROP COLUMN 会丢失 updated_at，前端将回退为「按 weekKey 后写优先」的合并策略
-- 执行前建议先做全量备份（看板「🔌 后端 → 全量 JSON 备份」或 pg_dump）
-- =====================================================================

begin;

drop trigger if exists trg_weekly_progress_touch on public.weekly_progress;
drop function if exists public.tg_weekly_progress_touch();

drop index if exists public.uq_weekly_progress_project_stage_week;
drop index if exists public.idx_weekly_progress_project_stage;

alter table public.weekly_progress drop column if exists updated_at;

commit;
