# 20261223_02 函数备份（删除/恢复去重改造前原文）

| 函数 | 签名 | md5 | 文件 |
|---|---|---|---|
| `delete_project` | `delete_project(text,text,text,text)` | `b6b287b8a52434030f5a75a93d6171d8` | `functions/delete_project__b6b287b8.sql` |
| `l4_delete_project` | `l4_delete_project(text,text,text,text)` | `b5c180ea939283545c4707b5f5173f1c` | `functions/l4_delete_project__b5c180ea.sql` |
| `l4_purge_deleted` | `l4_purge_deleted(text,integer)` | `af55bece9bee30290fccc9bbd8765ed6` | `functions/l4_purge_deleted__af55bece.sql` |
| `l4_restore_project` | `l4_restore_project(text,text,text,text)` | `4ea031a7f801cb76cd04efd902befa98` | `functions/l4_restore_project__4ea031a7.sql` |

## 改造前重复组（15 组）

| project_id | created_at | 条数 | ops |
|---|---|---|---|
| `p_1797848586693` | 2026-12-21 10:28:23.739634+00:00 | 2 | 旧版整行保存 | 删除项目 |
| `p_1797848586693` | 2026-12-21 10:28:21.698064+00:00 | 2 | 旧版整行保存 | 恢复项目 |
| `p_1797848586693` | 2026-12-21 10:23:54.652323+00:00 | 2 | 旧版整行保存 | 删除项目 |
| `p_1797848586693` | 2026-12-21 10:23:50.345235+00:00 | 2 | 旧版整行保存 | 恢复项目 |
| `p_1797848586693` | 2026-12-21 10:23:47.051873+00:00 | 2 | 旧版整行保存 | 删除项目 |
| `p_1797848586693` | 2026-12-21 10:23:07.435217+00:00 | 2 | insert | 保存项目 |
| `p_1797843106756` | 2026-12-21 09:46:00.596784+00:00 | 2 | 旧版整行保存 | 删除项目 |
| `_smoke` | 2026-12-21 09:45:57.582782+00:00 | 2 | 旧版整行保存 | 删除项目 |
| `p_1797843106756` | 2026-12-21 08:51:47.609510+00:00 | 2 | insert | 保存项目 |
| `focus_jk_ipv6` | 2026-11-20 07:19:19.268653+00:00 | 2 | insert | 周进展更新 |
| `focus_office_security` | 2026-11-20 07:16:41.553042+00:00 | 2 | insert | 周进展更新 |
| `focus_jtcloud` | 2026-11-20 07:14:43.155467+00:00 | 2 | insert | 周进展更新 |
| `focus_jtcloud` | 2026-11-20 07:14:32.328022+00:00 | 2 | insert | 周进展更新 |
| `_smoke` | 2026-11-17 01:55:48.164189+00:00 | 2 | insert | 旧版整行保存 |
| `_smoke` | 2026-11-17 01:55:46.237950+00:00 | 2 | insert | 旧版整行保存 |

## 基线

- change_log 行数：66
- max_id：126

