# v2.1 权限 B 批：统一能力判定层方案（待产品经理 L0–L4 矩阵）

> 状态：**方案待评审，本批不改权限代码**。等产品经理给出 L0–L4 能力矩阵后，按本文落地。
> 目标：把现在散落的 `canWrite()` / `requireWrite()` 三态判断收敛到单一判定层，避免 B 批新增角色时到处改条件。

## 1. 现状（v2.1 A 批后）

| 状态 | 判定 | 表现 |
| --- | --- | --- |
| ① 未连云端 | `sbEnabled() === false` | `canWrite()` 为 false，新增/编辑/删除全部被 `requireWrite` 拦截，只能浏览本机数据 |
| ② 已连云端、未填口令 | `sbEnabled() && !getEditCode()` | 只读：数据以云端为准，编辑入口隐藏，写操作 toast「只读模式」 |
| ③ 已连云端、口令通过 | `sbEnabled() && !!getEditCode()` | 可写：所有写操作走 RPC，口令由服务端函数再校验 |

现存问题：
- 只有「能写/不能写」两档，无法表达「可编辑但不能删除」「可导入但不能改权限」等 B 批要求。
- 判定逻辑分散在 `canWrite()`、`requireWrite()`、`refreshBackendBadge()`、各按钮 `display` 控制中，新增角色要逐处改。
- UI 可见性用 `cw` 布尔值直接控制，未与动作绑定，容易出现「按钮可见但点击被拦」或反之。
- 口令校验只在连接时做一次（`edit_code_ok`），后续失效无法感知。

## 2. 目标结构（单一定判层）

```js
// 能力枚举与矩阵由产品经理的 L0–L4 表驱动
const CAPABILITIES = ['view', 'export', 'editProject', 'deleteProject', 'importData', 'manageWeekly', 'manageMembers'];

// 统一上下文：唯一事实来源
function authContext() {
  return {
    mode: sbEnabled() ? 'cloud' : 'local',   // 是否连云端
    level: resolveLevel(),                    // L0–L4，取自矩阵 + 本机口令状态
    hasCode: !!getEditCode(),
    actor: actorName()
  };
}

// 唯一判定入口：所有 UI 与写操作都必须过这里
// 返回 { ok, reason, level }，不再返回裸布尔
function can(action) { ... }

// 写操作统一封装（替代散落的 requireWrite）
function requireCapability(action, fnName) {
  const r = can(action);
  if (!r.ok) { showToast(r.reason); return false; }
  return true;
}
```

落地要点：
1. `can()` 内部分三步：`mode` → `level` → 矩阵查表，缺省拒绝（默认拒绝原则）。
2. `refreshBackendBadge()` / 新增的 `applyCapabilities()` 只读 `can()` 结果控制按钮 `hidden/disabled`，不再各自判断 `cw`。
3. 数据层写函数（`pushProject` / `sbDeleteProject` / `sbUpsertWeekly` / 导入确认）在入口调用 `requireCapability`，并显式传动作名，便于日志与提示统一。
4. 服务端仍是最后防线：RPC 内 `edit_code_ok` 保留；B 批如需按角色区分的 RPC，再补 `role` 入参与校验，前端判定不作为安全边界。
5. 兼容开关 `capabilityLayer`（默认关）：关闭时 `canWrite()` 维持现状，`can()` 退化为「可写=②③ 同权」，保证可秒级回滚。
6. 迁移顺序（B 批执行）：先落 `can()` 与 `applyCapabilities()` 且开关关闭 → 灰度开启 → 按矩阵逐动作切换 → 移除旧 `canWrite` 分支（仅在确认无回滚需求后）。

## 3. 待产品经理确认（阻塞项）

- L0–L4 的准确定义与每个等级对 7 个动作的授权矩阵。
- 「本机离线编辑」是否算一个等级（现状①完全禁止编辑，可能影响无网场景）。
- 删除/恢复是否需要高于普通编辑的等级（涉及回收站与数据安全）。
- 口令（`edit_code`）与等级的关系：口令=最高级，还是口令只解锁到某一级。
- 成员管理是否走独立表/邀请制；本批不实现。

## 4. 验收与回滚

- 验收：矩阵每格至少一条 UI + 一条数据层断言（按钮可见性、点击、直接调用写函数被拦）。
- 回滚：关闭 `capabilityLayer` 即回到现有 `canWrite` 三态；代码回退按 B 批提交 revert，不涉及 SQL 变更前无需库回滚。
