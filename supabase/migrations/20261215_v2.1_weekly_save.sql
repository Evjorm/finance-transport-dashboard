-- =====================================================================
-- v2.1 周报真保存（up）
-- 目标：weekly_progress 增加 updated_at，前端加载按 updated_at 合并而非整段覆盖
-- 回滚：执行同目录 20261215_v2.1_weekly_save_down.sql
-- 说明：save_weekly RPC 保持原签名不变，本次只补列 / 触发器 / 索引
-- =====================================================================

begin;

-- 1) 更新时间列（历史行以迁移时间兜底，前端只在比较新旧时使用）
alter table public.weekly_progress add column if not exists updated_at timestamptz not null default now();

comment on column public.weekly_progress.updated_at is '最后更新时间；前端合并周报时按此字段取较新一条';

-- 2) 自动维护 updated_at
create or replace function public.tg_weekly_progress_touch()
returns trigger
language plpgsql
as $$
begin
  new.updated_at := now();
  return new;
end;
$$;

drop trigger if exists trg_weekly_progress_touch on public.weekly_progress;
create trigger trg_weekly_progress_touch
  before update on public.weekly_progress
  for each row execute function public.tg_weekly_progress_touch();

-- 3) 拉取索引
create index if not exists idx_weekly_progress_project_stage
  on public.weekly_progress (project_id, stage_key);

-- 4) 同项目 + 阶段 + 周次只保留一条；已有重复数据时跳过并提示，不阻断迁移
do $$
begin
  begin
    create unique index if not exists uq_weekly_progress_project_stage_week
      on public.weekly_progress (project_id, stage_key, week_key);
  exception when others then
    raise notice '跳过唯一索引 uq_weekly_progress_project_stage_week：存在重复数据（%），请先清理重复后手动创建。', sqlerrm;
  end;
end $$;

commit;
