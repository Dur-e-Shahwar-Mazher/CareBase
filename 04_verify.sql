-- Run after the schema and seed scripts. Reports explicit errors, not silent success.
USE CareBase;
GO
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_PADDING ON;
SET ANSI_WARNINGS ON;
SET ARITHABORT ON;
SET CONCAT_NULL_YIELDS_NULL ON;
SET NUMERIC_ROUNDABORT OFF;
IF (SELECT COUNT(*) FROM sys.tables WHERE schema_id=SCHEMA_ID('dbo'))<>52
    THROW 50002,'Expected exactly 52 dbo tables.',1;
IF EXISTS(SELECT 1 FROM sys.tables t WHERE t.schema_id=SCHEMA_ID('dbo') AND
    NOT EXISTS(SELECT 1 FROM sys.indexes i WHERE i.object_id=t.object_id AND i.is_primary_key=1))
    THROW 50002,'Every table must have a primary key.',1;
IF EXISTS(SELECT 1 FROM dbo.IPD_ADMISSION WHERE discharged_at IS NULL
          GROUP BY bed_id HAVING COUNT(*)>1)
    THROW 50002,'Multiple patients occupy one bed.',1;
IF EXISTS(SELECT 1 FROM dbo.IPD_ADMISSION WHERE discharged_at IS NULL
          GROUP BY patient_id HAVING COUNT(*)>1)
    THROW 50002,'A patient has multiple active beds.',1;
IF EXISTS(SELECT 1 FROM dbo.IPD_ADMISSION a
    JOIN dbo.PATIENT_VISIT v ON v.visit_id=a.visit_id
    JOIN dbo.BED b ON b.bed_id=a.bed_id JOIN dbo.WARD_UNIT w ON w.ward_id=b.ward_id
    JOIN dbo.DEPARTMENT d ON d.department_id=w.department_id
    WHERE v.visit_type<>'IPD' OR v.facility_id<>d.facility_id)
    THROW 50002,'Admission visit type or facility does not match its bed.',1;
IF EXISTS(SELECT 1 FROM dbo.APPOINTMENT a
    JOIN dbo.MEDICAL_STAFF s ON s.staff_id=a.doctor_id WHERE a.facility_id<>s.facility_id)
    THROW 50002,'Appointment facility does not match doctor facility.',1;
IF EXISTS(SELECT 1 FROM dbo.BLOOD_BANK_STOCK WHERE units<0)
    THROW 50002,'Blood inventory is negative.',1;
IF EXISTS(SELECT 1 FROM dbo.INSURANCE_POLICY WHERE remaining_balance<0 OR remaining_balance>annual_limit)
    THROW 50002,'Insurance balance is out of range.',1;
IF EXISTS(SELECT 1 FROM dbo.BILLING_INVOICE i
    JOIN dbo.INSURANCE_POLICY p ON p.policy_id=i.policy_id
    JOIN dbo.PATIENT_VISIT v ON v.visit_id=i.visit_id WHERE p.patient_id<>v.patient_id)
    THROW 50002,'Invoice policy belongs to another patient.',1;

-- Procedure guards must reject invalid operations and preserve stock/audit values.
DECLARE @stock_id int=(SELECT MIN(stock_id) FROM dbo.BLOOD_BANK_STOCK);
IF @stock_id IS NULL THROW 50002,'Seed data is missing.',1;
DECLARE @before int=(SELECT units FROM dbo.BLOOD_BANK_STOCK WHERE stock_id=@stock_id);
DECLARE @audit_before bigint=(SELECT COUNT_BIG(*) FROM dbo.HIPAA_AUDIT_LOG);
BEGIN TRY
    EXEC dbo.IssueBlood @stock_id=@stock_id,@units=2147483647,@user_id=1;
    THROW 50002,'Insufficient-stock request was unexpectedly accepted.',1;
END TRY
BEGIN CATCH
    IF ERROR_NUMBER()<>50001 THROW;
END CATCH;
IF (SELECT units FROM dbo.BLOOD_BANK_STOCK WHERE stock_id=@stock_id)<>@before
    THROW 50002,'Rejected request changed blood stock.',1;
IF (SELECT COUNT_BIG(*) FROM dbo.HIPAA_AUDIT_LOG)<>@audit_before
    THROW 50002,'Rejected request wrote a success audit event.',1;

DECLARE @occupied_bed int=(SELECT TOP(1) bed_id FROM dbo.IPD_ADMISSION WHERE discharged_at IS NULL);
IF @occupied_bed IS NOT NULL
BEGIN
    BEGIN TRY
        EXEC dbo.AdmitPatient @patient_id=9003,@bed_id=@occupied_bed,@user_id=1;
        THROW 50002,'Occupied-bed request was unexpectedly accepted.',1;
    END TRY
    BEGIN CATCH
        IF ERROR_NUMBER()<>50001 THROW;
    END CATCH;
END;

-- Verify successful stock decrement is exactly the requested amount, then roll back.
IF @before>=2
BEGIN
    BEGIN TRANSACTION;
    BEGIN TRY
        EXEC dbo.IssueBlood @stock_id=@stock_id,@units=2,@user_id=1;
        IF (SELECT units FROM dbo.BLOOD_BANK_STOCK WHERE stock_id=@stock_id)<>@before-2
            THROW 50002,'Blood issue did not decrement exactly two units.',1;
        IF (SELECT COUNT_BIG(*) FROM dbo.HIPAA_AUDIT_LOG)<>@audit_before+1
            THROW 50002,'Successful issue did not write exactly one audit event.',1;
        ROLLBACK;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK;
        THROW;
    END CATCH;
END;
PRINT 'PASS: 52 tables, keys, data invariants, admission guard and atomic stock/audit checks.';
GO
