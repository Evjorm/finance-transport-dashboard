# Supabase 运行时配置分离方案（config.js / window.__APP_CONFIG__）

> 状态：**已实施**（分支 `feat/env-config-separation`）：`index.html` 已改为运行时优先 + 内置兜底，新增 `config.example.js`，`.gitignore` 忽略 `config.js`；部署 workflow 与可选的缺失防护尚未实施。
> 目标：把硬编码的 Supabase URL / AnonKey 改为运行时配置，预发与生产各用一套；**未提供配置时行为与现在完全一致**（继续用内置值）。
> 现状：[index.html:2170-2173](../index.html#L2170-L2173) 硬编码 `SUPABASE_CONFIG { url, anonKey }`；[index.html:2192](../index.html#L2192) 用它 `createClient`；[index.html:2174](../index.html#L2174) / [2179-2183](../index.html#L2179-L2183) 仅允许本机覆盖 AnonKey，URL 无法覆盖。

## 1. 现状与约束

| 事实 | 影响 |
| --- | --- |
| URL 只有一个常量 `https://dvkuppytthuaankknzbu.supabase.co` | 预发与生产共用同一项目，无法隔离数据 |
| AnonKey 可被 `localStorage.finance_transport_sb_anon_key` 覆盖 | 换 key 但 URL 不变，只会连接失败 |
| 单文件、无构建、GitHub Pages 静态托管 | 不能依赖打包时注入，需要静态 `config.js` 或内联变量 |
| AnonKey 是公开角色密钥 | 可作为仓库变量/文件；**严禁 service_role** |

## 2. 推荐方案：`config.js` + `window.__APP_CONFIG__`

### 2.1 文件与加载顺序（最小改动）

在 [index.html](../index.html) 的 `<head>` 中、主业务脚本**之前**加载：

```html
<!-- 运行时配置：不存在时自动回退内置默认值 -->
<script src="./config.js"></script>
```

主脚本内把硬编码常量改为「运行时优先 + 内置兜底」：

```js
const APP_CONFIG = window.__APP_CONFIG__ || {};
const APP_ENV = APP_CONFIG.env || 'default';

const SUPABASE_CONFIG = {
  url: APP_CONFIG.supabaseUrl || 'https://dvkuppytthuaankknzbu.supabase.co',
  anonKey: APP_CONFIG.supabaseAnonKey || '<保留现有内置 AnonKey>'
};
```

- 没有 `config.js`、或 404、或字段为空 → 走 `||` 后面的现有值，**默认行为不变**。
- 建议同时打印一行：`console.info('[config] env=' + APP_ENV + ' url=' + SUPABASE_CONFIG.url)`，便于核验但不暴露 key。

### 2.2 可选防护（推荐，避免预发误连生产）

仅当显式声明了环境时才生效，不影响默认：

```js
if (APP_ENV !== 'default' && !APP_CONFIG.supabaseUrl) {
  // 预发/生产配置缺失：禁用写入并顶部提示，避免静默回退到内置生产 ref
  showToast('运行时配置缺失，已按只读模式运行，请联系管理员');
  // 或在页面顶部显示常驻横幅
}
```

### 2.3 与现有 AnonKey 覆盖的关系

- 建议：存在 `APP_CONFIG.supabaseAnonKey` 时，**忽略** `localStorage.finance_transport_sb_anon_key`，避免旧本机 key 覆盖新环境。
- 过渡期：保留现逻辑，但「🔌 后端 → 更换」仅作为临时排障；上线前清一次：
```js
localStorage.removeItem('finance_transport_sb_anon_key'); location.reload();
```

## 3. 两套配置示例

### 3.1 `config.js`（生产，部署时生成）

```js
window.__APP_CONFIG__ = {
  env: 'prod',
  supabaseUrl: 'https://dvkuppytthuaankknzbu.supabase.co',
  supabaseAnonKey: 'eyJhbGciOiJIUzI1NiIs...（生产 anon key）'
};
```

### 3.2 `config.preprod.js`（预发，部署时重命名为 config.js）

```js
window.__APP_CONFIG__ = {
  env: 'preprod',
  supabaseUrl: 'https://<预发项目ref>.supabase.co',
  supabaseAnonKey: 'eyJhbGciOiJIUzI1NiIs...（预发 anon key）'
};
```

### 3.3 `config.example.js`（入库模板，占位符）

```js
// 复制为 config.js 后填写；config.js 不提交（见 .gitignore）
window.__APP_CONFIG__ = {
  env: 'local',                 // local | preprod | prod
  supabaseUrl: 'https://<ref>.supabase.co',
  supabaseAnonKey: '<anon key>'
};
```

### 3.4 仓库与部署

```gitignore
# 运行时配置（各环境部署时生成）
config.js
config.local.js
```

GitHub Pages / 静态托管（无构建）可由 Actions 在发布前生成：

```yaml
- name: Generate runtime config
  run: |
    cat > config.js <<EOF
    window.__APP_CONFIG__ = {
      env: "${{ vars.APP_ENV }}",
      supabaseUrl: "${{ vars.SUPABASE_URL }}",
      supabaseAnonKey: "${{ vars.SUPABASE_ANON_KEY }}"
    };
    EOF
```

- `APP_ENV` / `SUPABASE_URL` / `SUPABASE_ANON_KEY` 放 GitHub **Variables**（AnonKey 可公开；不要放 service_role）。
- 预发与生产用不同 Pages 环境/分支，各自生成 `config.js`；`config.js` 不缓存（响应头 `Cache-Control: no-store`，或引用时加 `?v=<commit>`）。
- 备选方案：`<script>window.__APP_CONFIG__ = {...}</script>` 内联在 `index.html`，适合不能新增文件的托管，但每环境需一份 HTML，维护成本高，不推荐。

## 4. 代码改动清单（待实施，本次不改）

1. `index.html` `<head>` 增加 `config.js` 引用（放在 CDN 脚本之后、主脚本之前）。
2. `SUPABASE_CONFIG` 改为运行时优先 + 内置兜底；新增 `APP_ENV`。
3. `getAnonKey()`：运行时配置存在时优先运行时 key；否则维持 localStorage → 内置顺序。
4. 后端弹窗「Supabase 地址」旁可加环境徽标（`prod/preprod/local`）。
5. 可选防护：`env !== 'default'` 且 URL 缺失时只读 + 横幅。
6. `.gitignore` 增加 `config.js`；新增 `config.example.js`；更新部署 workflow。
7. 文档更新：部署说明补充「先生成 config.js 再发布」。

## 5. 验证方法

| # | 验证 | 通过标准 |
| --- | --- | --- |
| 1 | 打开看板 → `🔌 后端` | 「Supabase 地址」= 目标环境 URL |
| 2 | Console 执行 `window.__APP_CONFIG__` 与 `SUPABASE_CONFIG.url` | env 正确、URL 与预期一致 |
| 3 | Network 过滤 `supabase.co` | 仅请求目标 ref，无其他 ref 请求 |
| 4 | 用目标环境口令登录 | `verify_code` 成功；拿另一环境 token 来用应「登录已失效」 |
| 5 | 清除 `finance_transport_sb_anon_key` 后刷新 | 仍连目标环境（证明不是旧本机 key 生效） |
| 6 | 临时重命名 `config.js` 后刷新 | 回退内置默认值，页面仍可用（默认行为不变） |
| 7 | 预发配 `env=preprod`、删掉 `supabaseUrl` | 若启用 2.2 防护：只读 + 明确提示，不静默连生产 |
| 8 | 硬刷新/新无痕窗口 | 配置生效，无缓存旧 URL |

## 6. 风险与回滚

| 风险 | 处理 |
| --- | --- |
| `config.js` 被缓存导致切环境不生效 | `no-store` 或 `config.js?v=<commit>`；发布后硬刷新验证 |
| `config.js` 404 静默回退到内置生产 ref | 启用 §2.2 防护；CI 检查发布产物必须含 config.js |
| 两个环境共用同一域名/路径 | 浏览器 localStorage 共享（开关、编辑口令、本机覆盖 key）会串；建议不同域名或发布前清 key |
| AnonKey 泄露 | AnonKey 本身公开，安全边界靠 RLS/RPC；严禁把 service_role 放进来 |
| 回滚 | 删除/恢复旧 `config.js` 即回到内置 URL；或保留开关关闭，先回旧路径 |

**实施顺序建议**：加 `config.js` + 兜底（默认行为不变）→ 预发先接预发 ref 验证 → 生产补 `config.js`（值与内置一致）→ 观察一周后再评估是否移除硬编码兜底。
