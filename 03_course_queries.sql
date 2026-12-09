USE CareBase;
GO
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_PADDING ON;
SET ANSI_WARNINGS ON;
SET ARITHABORT ON;
SET CONCAT_NULL_YIELDS_NULL ON;
SET NUMERIC_ROUNDABORT OFF;
-- 1. JOIN: facilities, districts and provinces.
SELECT f.name hospital,d.name district,p.name province,f.sector
FROM dbo.HEALTHCARE_FACILITY f
JOIN dbo.DISTRICT d ON d.district_id=f.district_id
JOIN dbo.PROVINCE p ON p.province_id=d.province_id;

-- 2. GROUP BY and conditional aggregation: occupancy per facility.
SELECT f.name,COUNT(b.id) total_beds,
    SUM(CASE WHEN b.status='Occupied' THEN 1 ELSE 0 END) occupied,
    CAST(100.0*SUM(CASE WHEN b.status='Occupied' THEN 1 ELSE 0 END)
         /NULLIF(COUNT(b.id),0) AS decimal(5,2)) occupancy_percent
FROM dbo.HEALTHCARE_FACILITY f
LEFT JOIN dbo.v_Beds b ON b.facilityId=f.facility_id
GROUP BY f.name;

-- 3. HAVING: wards with at least one occupied bed.
SELECT facility,ward,COUNT(*) occupied
FROM dbo.v_Beds WHERE status='Occupied'
GROUP BY facility,ward HAVING COUNT(*)>=1;

-- 4. Subquery: patients with no active admission.
SELECT p.patient_id,p.mr_no,p.full_name FROM dbo.PATIENT p
WHERE NOT EXISTS(SELECT 1 FROM dbo.IPD_ADMISSION a
    WHERE a.patient_id=p.patient_id AND a.discharged_at IS NULL);

-- 5. Clinical history (one consultation may have multiple diagnoses).
SELECT p.mr_no,p.full_name,c.recorded_at,s.full_name doctor,i.icd11_code,i.name disease,d.severity,c.notes
FROM dbo.PATIENT p
JOIN dbo.PATIENT_VISIT v ON v.patient_id=p.patient_id
JOIN dbo.CONSULTATION c ON c.visit_id=v.visit_id
JOIN dbo.MEDICAL_STAFF s ON s.staff_id=c.doctor_id
JOIN dbo.DIAGNOSIS d ON d.consultation_id=c.consultation_id
JOIN dbo.ICD11_DISEASE i ON i.icd11_code=d.icd11_code
WHERE p.patient_id=9001 ORDER BY c.recorded_at DESC;

-- 6. Urgent pending tests with catalog turnaround time.
SELECT l.order_id,p.full_name,t.name,t.specimen,t.tat_minutes,l.ordered_at
FROM dbo.LAB_ORDER l JOIN dbo.LAB_TEST_CATALOG t ON t.test_code=l.test_code
JOIN dbo.PATIENT_VISIT v ON v.visit_id=l.visit_id
JOIN dbo.PATIENT p ON p.patient_id=v.patient_id
WHERE l.status='Pending' AND l.priority='Urgent';

-- 7. Low blood inventory: the interface uses strictly LESS THAN 10.
SELECT f.name,b.blood_group,b.component,b.units
FROM dbo.BLOOD_BANK_STOCK b JOIN dbo.HEALTHCARE_FACILITY f ON f.facility_id=b.facility_id
WHERE b.units<10 ORDER BY b.units;

-- 8. Outstanding balances: computed payable cannot disagree with invoice amounts.
SELECT i.invoice_id,p.full_name,i.total_billed,i.covered_amount,i.patient_payable,i.status
FROM dbo.BILLING_INVOICE i JOIN dbo.PATIENT_VISIT v ON v.visit_id=i.visit_id
JOIN dbo.PATIENT p ON p.patient_id=v.patient_id WHERE i.status='Unpaid';

-- 9. Trainee attendance below the course threshold (85%).
SELECT t.reg_no,t.full_name,r.attendance_percent,r.grade
FROM dbo.MEDICAL_TRAINEE t JOIN dbo.CLINICAL_ROTATION r ON r.trainee_id=t.trainee_id
WHERE r.attendance_percent<85;

-- 10. SQL Server schema dictionary: every table, primary key and column.
SELECT tb.name table_name,c.name column_name,ty.name data_type,c.max_length,c.is_nullable,
    CASE WHEN pk.column_id IS NOT NULL THEN 1 ELSE 0 END is_primary_key
FROM sys.tables tb JOIN sys.columns c ON c.object_id=tb.object_id
JOIN sys.types ty ON ty.user_type_id=c.user_type_id
LEFT JOIN (
    SELECT ic.object_id,ic.column_id FROM sys.indexes ix
    JOIN sys.index_columns ic ON ic.object_id=ix.object_id AND ic.index_id=ix.index_id
    WHERE ix.is_primary_key=1
) pk ON pk.object_id=c.object_id AND pk.column_id=c.column_id
WHERE tb.schema_id=SCHEMA_ID('dbo') ORDER BY tb.name,c.column_id;

-- 11. Foreign keys for drawing an ER diagram in SSMS.
SELECT fk.name constraint_name,OBJECT_NAME(fk.parent_object_id) child_table,
    pc.name child_column,OBJECT_NAME(fk.referenced_object_id) parent_table,rc.name parent_column
FROM sys.foreign_keys fk JOIN sys.foreign_key_columns fc ON fc.constraint_object_id=fk.object_id
JOIN sys.columns pc ON pc.object_id=fc.parent_object_id AND pc.column_id=fc.parent_column_id
JOIN sys.columns rc ON rc.object_id=fc.referenced_object_id AND rc.column_id=fc.referenced_column_id
ORDER BY parent_table,child_table;

-- 12. Pharmacy and vaccination entities supported by the SQL schema.
SELECT f.name facility,m.name medication,s.quantity
FROM dbo.FACILITY_PHARMACY_STOCK s
JOIN dbo.HEALTHCARE_FACILITY f ON f.facility_id=s.facility_id
JOIN dbo.MEDICATION m ON m.medication_id=s.medication_id;
SELECT p.full_name,v.vaccine,v.dose_no,v.administered_at
FROM dbo.VACCINATION_RECORD v JOIN dbo.PATIENT p ON p.patient_id=v.patient_id;

-- CRUD examples are intentionally rolled back. Identity gaps after rollback are normal.
BEGIN TRANSACTION;
DECLARE @medication_id int;
INSERT dbo.MEDICATION(name,form,strength) VALUES('Temporary demo medicine','Tablet','Demo strength');
SET @medication_id=CONVERT(int,SCOPE_IDENTITY());
UPDATE dbo.MEDICATION SET strength='Updated demo strength' WHERE medication_id=@medication_id;
SELECT * FROM dbo.MEDICATION WHERE medication_id=@medication_id;
DELETE dbo.MEDICATION WHERE medication_id=@medication_id;
ROLLBACK;
GO
