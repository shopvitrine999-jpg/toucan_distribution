// إعدادات مشروع Supabase للوحة الإدارة.
// لا تستخدم service_role key في المتصفح مطلقاً.
// لتجاوز المفتاح محلياً دون تعديل هذا الملف في Git، يمكنك إنشاء admin/config.local.js (مُستثنى في .gitignore).
window.TOUCAN_CONFIG = {
  SUPABASE_URL: "https://thctspctllobkwfdtmop.supabase.co",
  SUPABASE_ANON_KEY: "YOUR_SUPABASE_ANON_KEY"
};
