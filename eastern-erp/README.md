# الشرقية — نظام الاستيراد والتصدير والمحاسبة

**تنفيذ وإشراف: الأستاذ مجد السعيد**  
**الهاتف: 0952442472**

هذا مشروع مستقل عن تطبيق محاسبة الفروج. التطوير يجري على فرع `eastern-trading-erp` حتى لا يؤثر على المشروع السابق.

## المرحلة الحالية
- نموذج واجهات عربي RTL متجاوب للهواتف والشاشات الكبيرة.
- أقسام أولية: الرئيسية، الاستيراد، التصدير، النقل، المستودعات، شجرة الحسابات، الصناديق، التقارير، النسخ الاحتياطي، الصلاحيات.
- أرقام الأرصدة في لوحة التحكم placeholders وليست أرقاماً مالية فعلية.
- الأزرار المالية والنسخ الاحتياطي في هذه المرحلة شكلية؛ لم يتم ربطها بقاعدة بيانات أو Google Drive بعد.

## قرارات معمارية مطلوبة قبل التشغيل الحقيقي
1. قاعدة بيانات مركزية مشتركة لكل أجهزة Android، مع واجهة قابلة للتشغيل لاحقاً على Windows.
2. دفتر أستاذ مزدوج القيد، وفترات مالية، وترقيم مستندات، ومنع تعديل القيود المرحلة دون صلاحية.
3. تكلفة الشحنة موزعة على المواد وفق أساس توزيع محدد وقابل للتدقيق، مع فصل البيع من ظهر السفينة عن البيع بعد التخزين.
4. سجل مستقل للسلف وتسويتها، وعدم تسجيل السلفة كمصروف نهائي قبل تسويتها.
5. مخزون متعدد المستودعات وحركات استلام وصرف ومناقلة وجرد.
6. سعر صرف محفوظ مع كل مستند؛ لا يعاد تغيير أسعار الصرف التاريخية عند تحديث سعر اليوم.
7. صلاحيات على مستوى الوظيفة والمستودع والصندوق، وسجل تدقيق.
8. نسخ احتياطي مشفر ومجدول من قاعدة البيانات المركزية، مع اختبار الاستعادة وتكامل Google Drive عبر تفويض آمن.

## شجرة الحسابات
ستُبنى كدليل هرمي برقم حساب، اسم، حساب أب، مستوى، طبيعة، تصنيف مالي، قابلية الترحيل، عملة، وحساب رقابي عند الحاجة. الأرقام الظاهرة في النموذج توضيحية فقط ولا تدّعي مطابقة نسخة محددة من الأمين أو البازار.

## معيار القبول
لا تُعتبر أي وظيفة مكتملة حتى تنجح اختبارات محاسبية من الشراء والمصاريف والسلف والتوزيع والنقل والاستلام والبيع والتحصيل وإعداد التقارير، مع مطابقة القيود والأرصدة يدوياً.

## Android shell
A separate Android module exists at `easternapp/` with application ID `com.eastern.trading`. It loads the Arabic prototype from local assets. This is a UI shell only; it is not yet a production accounting client and currently has no authenticated API connection.

## Database draft
The first PostgreSQL schema draft is at `database/schema.sql`. It defines currencies and dated rates, hierarchical accounts, counterparties, warehouses, items, shipments, shipment landed costs and allocations, cash accounts, advances, double-entry journal tables, inventory movements, transport trips, users/roles/permissions, and audit log.

The schema is a design baseline, not a production migration. Before production, it requires review, database constraints/triggers for balanced posting and immutability, secure authentication, tenant/company scoping, row-level authorization, and end-to-end accounting tests.
