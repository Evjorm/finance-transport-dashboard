// 预发配置模板：复制为 config.js 并填入真实值后部署
// 未填 supabaseUrl 时页面强制离线运行，不会回退到内置生产地址
window.__APP_CONFIG__ = {
  env: 'preprod',
  supabaseUrl: 'https://<PREPROD_REF>.supabase.co',
  supabaseAnonKey: '<PREPROD_ANON_KEY>'
};
