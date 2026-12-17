-- Eastern Trading ERP - initial Arabic chart template.
-- Company-specific starter chart; NOT a verbatim copy of any proprietary Amine/Bazaar release.
-- Parent nodes are non-postable. Leaf nodes are postable.
BEGIN;

INSERT INTO accounts(code,name_ar,parent_id,level_no,account_class,normal_side,statement_group,is_postable,is_control,currency_code)
VALUES
('1','الأصول',NULL,1,'ASSET','D','BALANCE',false,false,NULL),
('2','الالتزامات',NULL,1,'LIABILITY','C','BALANCE',false,false,NULL),
('3','حقوق الملكية',NULL,1,'EQUITY','C','BALANCE',false,false,NULL),
('4','الإيرادات',NULL,1,'REVENUE','C','PROFIT_LOSS',false,false,NULL),
('5','تكلفة البضاعة المباعة',NULL,1,'COGS','D','TRADING',false,false,NULL),
('6','المصروفات',NULL,1,'EXPENSE','D','PROFIT_LOSS',false,false,NULL)
ON CONFLICT(code) DO NOTHING;

INSERT INTO accounts(code,name_ar,parent_id,level_no,account_class,normal_side,statement_group,is_postable,is_control)
SELECT v.code,v.name_ar,p.id,v.level_no,v.account_class,v.normal_side,v.statement_group,false,false
FROM (VALUES
('11','الأصول المتداولة','1',2,'ASSET','D','BALANCE'),
('12','الأصول الثابتة','1',2,'ASSET','D','BALANCE'),
('21','الالتزامات المتداولة','2',2,'LIABILITY','C','BALANCE'),
('22','الالتزامات طويلة الأجل','2',2,'LIABILITY','C','BALANCE'),
('31','رأس المال والاحتياطيات','3',2,'EQUITY','C','BALANCE'),
('41','إيرادات المبيعات','4',2,'REVENUE','C','PROFIT_LOSS'),
('42','إيرادات أخرى','4',2,'REVENUE','C','PROFIT_LOSS'),
('51','تكلفة البضاعة المباعة','5',2,'COGS','D','TRADING'),
('61','مصروفات تشغيلية وإدارية','6',2,'EXPENSE','D','PROFIT_LOSS'),
('62','مصروفات تمويلية وفروقات عملة','6',2,'EXPENSE','D','PROFIT_LOSS')
) AS v(code,name_ar,parent_code,level_no,account_class,normal_side,statement_group)
JOIN accounts p ON p.code=v.parent_code
ON CONFLICT(code) DO NOTHING;

INSERT INTO accounts(code,name_ar,parent_id,level_no,account_class,normal_side,statement_group,is_postable,is_control)
SELECT v.code,v.name_ar,p.id,3,v.account_class,v.normal_side,v.statement_group,false,false
FROM (VALUES
('111','النقدية وما في حكمها','11','ASSET','D','BALANCE'),
('112','الذمم المدينة والسلف','11','ASSET','D','BALANCE'),
('113','المخزون والبضائع','11','ASSET','D','BALANCE'),
('114','المصاريف المدفوعة مقدماً','11','ASSET','D','BALANCE'),
('121','الممتلكات والمعدات','12','ASSET','D','BALANCE'),
('211','ذمم الموردين والدائنون','21','LIABILITY','C','BALANCE'),
('212','سلف وقبوضات العملاء','21','LIABILITY','C','BALANCE'),
('213','ضرائب ورسوم مستحقة','21','LIABILITY','C','BALANCE'),
('311','رأس المال','31','EQUITY','C','BALANCE'),
('312','الأرباح المحتجزة','31','EQUITY','C','BALANCE'),
('411','مبيعات البضائع','41','REVENUE','C','PROFIT_LOSS'),
('421','إيرادات متنوعة','42','REVENUE','C','PROFIT_LOSS'),
('511','تكلفة البضائع المباعة','51','COGS','D','TRADING'),
('611','رواتب وأجور','61','EXPENSE','D','PROFIT_LOSS'),
('612','إيجارات ومرافق','61','EXPENSE','D','PROFIT_LOSS'),
('613','مصاريف إدارية وعمومية','61','EXPENSE','D','PROFIT_LOSS'),
('621','عمولات ومصاريف مصرفية','62','EXPENSE','D','PROFIT_LOSS'),
('622','فروقات تقييم عملات','62','EXPENSE','D','PROFIT_LOSS')
) AS v(code,name_ar,parent_code,account_class,normal_side,statement_group)
JOIN accounts p ON p.code=v.parent_code
ON CONFLICT(code) DO NOTHING;

INSERT INTO accounts(code,name_ar,parent_id,level_no,account_class,normal_side,statement_group,is_postable,is_control,currency_code)
SELECT v.code,v.name_ar,p.id,4,v.account_class,v.normal_side,v.statement_group,true,v.is_control,v.currency_code
FROM (VALUES
('11101','الصندوق السوري 1','111','ASSET','D','BALANCE',false,'SYP'),
('11102','الصندوق السوري 2','111','ASSET','D','BALANCE',false,'SYP'),
('11103','الصندوق دولار 1','111','ASSET','D','BALANCE',false,'USD'),
('11104','الصندوق دولار 2','111','ASSET','D','BALANCE',false,'USD'),
('11105','غولد ماستر','111','ASSET','D','BALANCE',false,'SYP'),
('11106','شام كاش سوري','111','ASSET','D','BALANCE',false,'SYP'),
('11107','شام كاش دولار','111','ASSET','D','BALANCE',false,'USD'),
('11108','البنوك','111','ASSET','D','BALANCE',false,NULL),
('11201','ذمم العملاء','112','ASSET','D','BALANCE',true,NULL),
('11202','سلف المخلصين','112','ASSET','D','BALANCE',true,NULL),
('11203','سلف شركات النقل','112','ASSET','D','BALANCE',true,NULL),
('11301','مخزون المستودعات','113','ASSET','D','BALANCE',false,NULL),
('11302','بضاعة على ظهر السفينة','113','ASSET','D','BALANCE',false,NULL),
('11401','مصاريف شحن مدفوعة مقدماً','114','ASSET','D','BALANCE',false,NULL),
('12101','أثاث وتجهيزات','121','ASSET','D','BALANCE',false,NULL),
('21101','ذمم الموردين','211','LIABILITY','C','BALANCE',true,NULL),
('21201','دفعات مقدمة من العملاء','212','LIABILITY','C','BALANCE',true,NULL),
('21301','جمارك وضرائب مستحقة','213','LIABILITY','C','BALANCE',false,NULL),
('31101','رأس المال','311','EQUITY','C','BALANCE',false,NULL),
('31201','أرباح سنوات سابقة','312','EQUITY','C','BALANCE',false,NULL),
('41101','مبيعات استيراد وتجارة','411','REVENUE','C','PROFIT_LOSS',false,NULL),
('41102','مبيعات تصدير','411','REVENUE','C','PROFIT_LOSS',false,NULL),
('42101','إيرادات أخرى','421','REVENUE','C','PROFIT_LOSS',false,NULL),
('51101','تكلفة البضاعة المباعة','511','COGS','D','TRADING',false,NULL),
('61101','رواتب وأجور','611','EXPENSE','D','PROFIT_LOSS',false,NULL),
('61102','إيجارات','612','EXPENSE','D','PROFIT_LOSS',false,NULL),
('61301','مصاريف مكتبية ونثرية','613','EXPENSE','D','PROFIT_LOSS',false,NULL),
('61302','اتصالات وإنترنت','613','EXPENSE','D','PROFIT_LOSS',false,NULL),
('62101','عمولات مصرفية','621','EXPENSE','D','PROFIT_LOSS',false,NULL),
('62201','خسائر فروقات عملة','622','EXPENSE','D','PROFIT_LOSS',false,NULL)
) AS v(code,name_ar,parent_code,account_class,normal_side,statement_group,is_control,currency_code)
JOIN accounts p ON p.code=v.parent_code
ON CONFLICT(code) DO NOTHING;

-- Add dedicated landed-cost expense/cost accounts as separate children of COGS.
INSERT INTO accounts(code,name_ar,parent_id,level_no,account_class,normal_side,statement_group,is_postable,is_control)
SELECT v.code,v.name_ar,p.id,3,'COGS','D','TRADING',true,false
FROM (VALUES
('51201','تكلفة الشحن البحري'),
('51202','الجمارك والتخليص'),
('51203','رسوم ومصاريف الميناء'),
('51204','النقل الداخلي المحمل على المخزون'),
('51205','التأمين والمناولة')
) AS v(code,name_ar)
JOIN accounts p ON p.code='51'
ON CONFLICT(code) DO NOTHING;

COMMIT;
