# 金融交通项目看板 · 试点静态部署包

本目录是可直接拷到内网静态服务器的自包含包：无构建、无 Node 运行时、不依赖外网字体与 CDN。

## 1. 目录结构

```
pilot/
├── index.html            # 单文件应用（含全部样式与业务逻辑）
├── vendor/
│   ├── xlsx.full.min.js  # SheetJS 0.18.5（固定版本，Excel 导入导出）
│   └── supabase.min.js   # supabase-js 2.45.4（固定版本，多人协同）
├── config.js             # 运行时配置（**占位符，部署前必须改**）
├── config.preprod.js     # 预发配置模板
├── config.example.js     # 通用配置模板
└── README.md
```

## 2. 部署前必做

1. 编辑 `config.js`，填入真实的预发/生产 Supabase 信息：
   ```js
   window.__APP_CONFIG__ = {
     env: 'preprod',
     supabaseUrl: 'https://<你的项目ref>.supabase.co',
     supabaseAnonKey: '<你的 anon key>'
   };
   ```
   - `config.js` 当前为空占位；未填 `supabaseUrl` 时页面会**强制离线运行**（只读本机），不会连生产库。
   - 本包已移除源码内置的生产地址与 anon key，**不存在可用的内置密钥**，必须通过 `config.js` 注入。
   - 本包**默认开启 v2.2 权限层**（新浏览器首次打开即为 L1 只读，需 L3/L4 口令登录）；源码根目录 `index.html` 仍默认关闭。
   - 只放 anon key；**严禁** 服务端高权限密钥。
2. 确认 `vendor/` 两个文件随包上传（缺失时会尝试 CDN，内网通常不可达）。
3. 全部文件放在同一静态目录，`index.html` 与 `config.js`、`vendor/` 平级。

## 3. Nginx 静态托管（示例）

```nginx
server {
    listen 80;
    server_name dashboard.internal;          # 换成内网域名或 IP

    root /srv/finance-dashboard/current;      # 指向当前版本目录（见回滚）
    index index.html;

    # 配置不缓存，便于切换环境后立即生效
    location = /config.js {
        add_header Cache-Control "no-store";
    }

    # 第三方库固定版本，可长缓存
    location /vendor/ {
        expires 30d;
        add_header Cache-Control "public, max-age=2592000, immutable";
    }

    location / {
        try_files $uri $uri/ /index.html;
    }
}
```

生效：

```bash
sudo nginx -t && sudo systemctl reload nginx
```

### HTTPS（可选）

- 内网可用自签证书或单位 CA；监听 443 并 80 跳转即可。
- 不启用 HTTPS 也能正常浏览和使用 Supabase（API 本身走 HTTPS）；但浏览器「复制链接」等剪贴板能力在部分版本要求安全上下文，建议生产上 HTTPS。
- 若用自签证书，需给客户端下发根证书，否则首次访问会告警。

## 4. 发布与回滚

按版本目录发布，`current` 软链切换，回滚只改软链：

```bash
# 发布
sudo mkdir -p /srv/finance-dashboard/releases/20261218-1
sudo cp -r pilot/* /srv/finance-dashboard/releases/20261218-1/
sudo ln -sfn /srv/finance-dashboard/releases/20261218-1 /srv/finance-dashboard/current
sudo nginx -t && sudo systemctl reload nginx

# 回滚到上一版（示例）
sudo ln -sfn /srv/finance-dashboard/releases/20261217-1 /srv/finance-dashboard/current
sudo systemctl reload nginx
```

回滚注意：

- 前端静态回滚不影响数据库；若同时回退了 Supabase SQL，按 `docs/rollback-v2.1.md` 执行。
- 权限层开关在浏览器 localStorage：升级后如需回到旧路径，L4 登录 →「🔌 后端」→ 取消 `v2.2 权限层`；无 L4 会话时用 `docs/pilot-enable-runbook.md` 第 3.1 节 Console 脚本。
- `config.js` 改动只需替换文件并刷新（已设 `no-store`）。

## 5. 断网/内网可用性

- 字体改为系统字体栈，无 Google Fonts 请求。
- `vendor/` 本地加载，Excel 导入导出不依赖外网；本地缺失时才回退 CDN（内网通常失败）。
- 断网时：页面可浏览、打印/PDF、本机数据可看；Excel 仍可用；Supabase 同步暂停并提示离线，恢复网络后可重试。
- 首次打开若 `config.js` 未填，会提示「未连接 Supabase / 离线」，属预期。

## 6. 上线验收（5 分钟）

1. 浏览器打开地址，顶栏出现 `v2.2`，无字体/脚本外网报错。
2. F12 → Network 过滤 `fonts.googleapis`、`cdn.jsdelivr`：不应有请求（除非 vendor 缺失触发兜底）。
3. 控制台执行 `XLSX.version` 与 `typeof supabase`：分别有版本号与 `object`。
4. 导出 Excel、再导入同一文件：数据往返正常。
5. 断网（或禁用网卡）后刷新：页面仍可读，提示离线；Excel 导出仍可用。
6. 多人协同：另一台机器打开同一地址，修改后刷新可见（需 Supabase 可达、权限口令正确）。

## 7. 安全与限制

- `config.js` 与 `vendor/` 都是公开静态资源；anon key 本就公开，安全边界依赖 Supabase RLS/RPC。
- 本包不含数据库迁移脚本，SQL 在仓库 `supabase/migrations/`，由 DBA 单独执行。
- 试点期权限（L1/L3/L4）为界面 + RPC 约束；`hard_lock` 未执行前，匿名直写基表仍可能绕过界面，请勿对外公开地址与 anon key。

## 8. GitHub Pages 部署（可选）

仓库已提供 `.github/workflows/deploy-pilot-pages.yml`，只发布 `pilot/` 目录；根目录 `index.html` 不会进入站点。

### 前提条件

- **仓库可见性**：GitHub Pages 对 **public** 仓库免费；**private 仓库 + Free 计划不支持 Pages**，需 Pro/Team/Enterprise。请在 GitHub 仓库 Settings 中确认。
- 需要仓库管理员权限，能修改 Settings → Pages 与 Actions secrets。
- 当前 workflow 触发分支为 `feat/v2.2-permissions`；合并到 main 后需同步修改 `branches`。

### 首次部署

1. 仓库 **Settings → Pages → Build and deployment → Source** 选择 **GitHub Actions**（不是 “Deploy from a branch”）。
2. **Settings → Secrets and variables → Actions → New repository secret**，添加：
   - `SUPABASE_PILOT_URL`：`https://<pilot-ref>.supabase.co`
   - `SUPABASE_PILOT_ANON_KEY`：对应 anon key（**不是**服务端高权限密钥）
3. 推送 `pilot/` 或 workflow 改动到 `feat/v2.2-permissions`，触发 **Deploy pilot to GitHub Pages**；也可在 **Actions** 页手动 **Run workflow**。
4. 首次成功后，Pages 地址为：
   `https://<owner>.github.io/<repo>/`
   在 **Actions → 对应 run → deploy** 中可看到 `page_url`。

> workflow 在构建时生成 `pilot/config.js`，仓库内该文件始终是空占位，不会提交真实 key。

### 自定义域名（可选）

1. Settings → Pages → Custom domain 填域名并保存；
2. DNS 添加 `CNAME` 指向 `<owner>.github.io`（或按 GitHub 提示配置）；
3. 等待证书签发后勾选 **Enforce HTTPS**；
4. 若使用自定义域名，建议在 `pilot/` 下增加 `CNAME` 文件（内容为域名），随部署发布。

### 回滚

- **最快**：Actions → 找到上一个成功的 **Deploy pilot to GitHub Pages** → **Re-run all jobs**，重新发布上一版 artifact。
- **按提交**：`git revert` 目标提交并推送，触发一次新部署；不要强推历史。
- **仅回退配置**：修改 `SUPABASE_PILOT_*` secrets 后重新 Run workflow（改回旧 Supabase 项目/密钥）。
- Pages 部署历史可在仓库 **Environments → github-pages** 查看；artifact 保留期受仓库 Actions 设置限制，过期后需用提交回滚。

### 排错

| 现象 | 处理 |
| --- | --- |
| workflow 报缺少 secret | 检查 Settings → Secrets → Actions 名称是否完全一致 |
| Pages 页面 404 | 确认 Pages Source 已选 GitHub Actions，且 deploy job 成功 |
| 页面能开但连不上 Supabase | 查看构建日志中 URL 校验；确认 anon key 与 URL 同项目 |
| 私有仓库无法启用 Pages | 升级计划或将仓库设为 public（注意代码与历史中的 key） |

Deploy trigger: 2026-12-21
