-- Migration 010
BEGIN;
INSERT INTO permissions(permission_code,description_ar) VALUES ('ITEM_CREATE','إضافة مادة جديدة'),('WAREHOUSE_CREATE','إضافة مستودع'),('SHIPMENT_CREATE','إنشاء شحنة'),('SHIPMENT_COST_ALLOCATE','توزيع تكاليف الشحنات'),('SALES_POST','ترحيل المبيعات'),('INVENTORY_TRANSFER','مناقلة مخزون'),('PURCHASE_CREATE','إنشاء شراء'),('PURCHASE_POST','ترحيل شراء'),('SALES_CREATE','إنشاء فاتورة بيع'),('EXPENSE_CREATE','تسجيل مصروف'),('CASH_TRANSFER','تحويل نقدي'),('ADVANCE_MANAGE','إدارة السلف'),('BACKUP_CREATE','إنشاء نسخة'),('BACKUP_RESTORE','استعادة نسخة'),('USER_ADMIN','إدارة المستخدمين') ON CONFLICT(permission_code) DO NOTHING;
COMMIT;
