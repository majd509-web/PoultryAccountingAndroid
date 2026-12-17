-- Add explicit read permissions used by the API route guard.
INSERT INTO public.permissions(permission_code, description_ar)
VALUES
 ('DASHBOARD_VIEW','عرض لوحة المعلومات'),
 ('ACCOUNTS_VIEW','عرض شجرة الحسابات'),
 ('COUNTERPARTY_VIEW','عرض الموردين والعملاء والأطراف'),
 ('WAREHOUSE_VIEW','عرض المستودعات'),
 ('ITEM_VIEW','عرض دليل المواد'),
 ('SHIPMENT_VIEW','عرض الشحنات والبيانات الجمركية'),
 ('PURCHASE_VIEW','عرض فواتير الشراء'),
 ('SALES_VIEW','عرض فواتير البيع'),
 ('TRANSPORT_VIEW','عرض عمليات النقل'),
 ('CASH_ACCOUNT_VIEW','عرض الصناديق والحسابات النقدية'),
 ('PACKAGING_VIEW','عرض سندات التغليف'),
 ('INVENTORY_VIEW','عرض أرصدة وحركات المخزون'),
 ('ADVANCE_VIEW','عرض السلف'),
 ('EXPENSE_VIEW','عرض المصروفات'),
 ('BACKUP_VIEW','عرض سجل النسخ الاحتياطية'),
 ('JOURNAL_VIEW','عرض القيود اليومية'),
 ('REPORT_VIEW','عرض التقارير المالية')
ON CONFLICT (permission_code) DO NOTHING;
