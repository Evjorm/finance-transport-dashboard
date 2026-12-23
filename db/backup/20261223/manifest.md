# 20261223 函数备份（apply 前原文）

| 函数 | 签名 | md5 | 文件 |
|---|---|---|---|
| `app_log` | `app_log(text,text,text,text,text,text,jsonb,text)` | `ee0f2fba02a424233fa1506f4ff2f77c` | `functions/app_log__ee0f2fba.sql` |
| `app_upsert_project` | `app_upsert_project(jsonb,text,text,text,text)` | `851d317a09ebb69ce3ac3ff89d4b655f` | `functions/app_upsert_project__851d317a.sql` |
| `delete_project` | `delete_project(text,text,text,text)` | `b6b287b8a52434030f5a75a93d6171d8` | `functions/delete_project__b6b287b8.sql` |
| `l3_patch_issue` | `l3_patch_issue(text,jsonb,date,text,text,text,text,text)` | `1a2a6fd8e5facc5eb5cf800c7612864b` | `functions/l3_patch_issue__1a2a6fd8.sql` |
| `patch_issue` | `patch_issue(text,jsonb,text,text,text,text,text,text)` | `cd2b89d7b8937ca1602118c325acf9bd` | `functions/patch_issue__cd2b89d7.sql` |
| `patch_project` | `patch_project(text,jsonb,jsonb,integer,text,text,text,text)` | `4f84efac736d3fd5d0090b811d660340` | `functions/patch_project__4f84efac.sql` |
| `save_project` | `save_project(jsonb,text)` | `c025052e21e00ab1258e68dd27d6923b` | `functions/save_project__c025052e.sql` |
| `save_project_issue` | `save_project_issue(text,jsonb,text)` | `53d9f03a28534efb4d377714e6c3f509` | `functions/save_project_issue__53d9f03a.sql` |
| `trg_projects_audit` | `trg_projects_audit()` | `828f74d2e438c68b9e56e5babd3ccd7c` | `functions/trg_projects_audit__828f74d2.sql` |

## 基线计数

- change_log 行数：66
- change_log max_id：126
- projects 行数：12（快照见 projects_snapshot.csv）

