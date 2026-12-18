// 运行时配置示例（复制为 config.js 后填写；config.js 已被 .gitignore 忽略，不入库）
// 说明：
//   1) 与 index.html 同目录部署；字段缺失或文件不存在时，页面自动回退内置默认值。
//   2) AnonKey 是公开角色密钥，可随前端分发；严禁把 service_role 放进来。
//   3) env 仅用于标识与排查，不参与鉴权；建议 local / preprod / prod。
window.__APP_CONFIG__ = {
  env: 'local',
  supabaseUrl: 'https://<project-ref>.supabase.co',
  supabaseAnonKey: '<anon-key>'
};

/* ---- 预发示例（另存为 config.preprod.js，部署时重命名为 config.js）----
window.__APP_CONFIG__ = {
  env: 'preprod',
  supabaseUrl: 'https://<preprod-ref>.supabase.co',
  supabaseAnonKey: '<preprod-anon-key>'
};
*/

/* ---- 生产示例（另存为 config.prod.js，部署时重命名为 config.js）----
window.__APP_CONFIG__ = {
  env: 'prod',
  supabaseUrl: 'https://dvkuppytthuaankknzbu.supabase.co',
  supabaseAnonKey: '<prod-anon-key>'
};
*/
