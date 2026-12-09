-- Run in SSMS against a NEW database. Requires SQL Server 2019 or later.
USE master;
GO
IF DB_ID(N'CareBase') IS NULL CREATE DATABASE CareBase;
GO
USE CareBase;
GO
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_PADDING ON;
SET ANSI_WARNINGS ON;
SET ARITHABORT ON;
SET CONCAT_NULL_YIELDS_NULL ON;
SET NUMERIC_ROUNDABORT OFF;
GO
-- M1: geography and facilities (10 tables)
CREATE TABLE dbo.PROVINCE (
    province_id int IDENTITY PRIMARY KEY,
    name nvarchar(80) NOT NULL UNIQUE
);
CREATE TABLE dbo.DISTRICT (
    district_id int IDENTITY PRIMARY KEY,
    province_id int NOT NULL REFERENCES dbo.PROVINCE(province_id),
    name nvarchar(80) NOT NULL,
    UNIQUE(province_id, name)
);
CREATE TABLE dbo.HEALTHCARE_FACILITY (
    facility_id int IDENTITY(1001,1) PRIMARY KEY,
    district_id int NOT NULL REFERENCES dbo.DISTRICT(district_id),
    name nvarchar(160) NOT NULL UNIQUE,
    tier nvarchar(80) NOT NULL,
    sector varchar(10) NOT NULL CHECK(sector IN ('Public','Private')),
    helpline varchar(30) NOT NULL
);
CREATE TABLE dbo.HOSPITAL (
    facility_id int PRIMARY KEY REFERENCES dbo.HEALTHCARE_FACILITY(facility_id),
    emergency_service bit NOT NULL DEFAULT 1
);
CREATE TABLE dbo.TEACHING_HOSPITAL (
    facility_id int PRIMARY KEY REFERENCES dbo.HOSPITAL(facility_id),
    accreditation nvarchar(100) NOT NULL
);
CREATE TABLE dbo.CLINICAL_HOSPITAL (
    facility_id int PRIMARY KEY REFERENCES dbo.HOSPITAL(facility_id),
    service_profile nvarchar(160) NOT NULL
);
CREATE TABLE dbo.CLINIC_BHU (
    facility_id int PRIMARY KEY REFERENCES dbo.HEALTHCARE_FACILITY(facility_id),
    clinic_type varchar(20) NOT NULL CHECK(clinic_type IN ('BHU','Clinic')),
    opening_hours nvarchar(80) NOT NULL
);
CREATE TABLE dbo.DEPARTMENT (
    department_id int IDENTITY PRIMARY KEY,
    facility_id int NOT NULL REFERENCES dbo.HEALTHCARE_FACILITY(facility_id),
    name nvarchar(100) NOT NULL,
    UNIQUE(facility_id,name)
);
CREATE TABLE dbo.WARD_UNIT (
    ward_id int IDENTITY PRIMARY KEY,
    department_id int NOT NULL REFERENCES dbo.DEPARTMENT(department_id),
    name nvarchar(100) NOT NULL,
    unit_type varchar(20) NOT NULL CHECK(unit_type IN ('Isolation','CCU','ICU','General')),
    UNIQUE(department_id,name)
);
CREATE TABLE dbo.BED (
    bed_id int IDENTITY PRIMARY KEY,
    ward_id int NOT NULL REFERENCES dbo.WARD_UNIT(ward_id),
    bed_no varchar(30) NOT NULL,
    has_oxygen bit NOT NULL,
    operational_status varchar(20) NOT NULL DEFAULT 'Ready'
        CHECK(operational_status IN ('Ready','Maintenance')),
    UNIQUE(ward_id,bed_no)
);
-- M2: staff and duty roster (9 tables)
CREATE TABLE dbo.MEDICAL_STAFF (
    staff_id int IDENTITY(501,1) PRIMARY KEY,
    facility_id int NOT NULL REFERENCES dbo.HEALTHCARE_FACILITY(facility_id),
    full_name nvarchar(120) NOT NULL,
    role varchar(30) NOT NULL CHECK(role IN ('Doctor','Nurse','Lab Technician','Allied Health','Paramedic / EMS')),
    license_no varchar(50) NOT NULL UNIQUE,
    status varchar(20) NOT NULL DEFAULT 'On Duty' CHECK(status IN ('On Duty','Off Duty','Dispatched'))
);
CREATE TABLE dbo.DOCTOR (
    staff_id int PRIMARY KEY REFERENCES dbo.MEDICAL_STAFF(staff_id)
);
CREATE TABLE dbo.NURSE (
    staff_id int PRIMARY KEY REFERENCES dbo.MEDICAL_STAFF(staff_id),
    nursing_unit nvarchar(100) NOT NULL
);
CREATE TABLE dbo.LAB_TECHNICIAN (
    staff_id int PRIMARY KEY REFERENCES dbo.MEDICAL_STAFF(staff_id),
    lab_section nvarchar(100) NOT NULL
);
CREATE TABLE dbo.ALLIED_HEALTH_STAFF (
    staff_id int PRIMARY KEY REFERENCES dbo.MEDICAL_STAFF(staff_id),
    discipline nvarchar(100) NOT NULL
);
CREATE TABLE dbo.PARAMEDIC_EMS (
    staff_id int PRIMARY KEY REFERENCES dbo.MEDICAL_STAFF(staff_id),
    qualification nvarchar(100) NOT NULL
);
CREATE TABLE dbo.SPECIALIZATION (
    specialization_id int IDENTITY PRIMARY KEY,
    name nvarchar(100) NOT NULL UNIQUE
);
CREATE TABLE dbo.DOCTOR_SPECIALIZATION (
    staff_id int NOT NULL REFERENCES dbo.DOCTOR(staff_id),
    specialization_id int NOT NULL REFERENCES dbo.SPECIALIZATION(specialization_id),
    PRIMARY KEY(staff_id,specialization_id)
);
CREATE TABLE dbo.STAFF_SHIFT_ROSTER (
    roster_id int IDENTITY PRIMARY KEY,
    staff_id int NOT NULL REFERENCES dbo.MEDICAL_STAFF(staff_id),
    starts_at datetime2 NOT NULL,
    ends_at datetime2 NOT NULL,
    label nvarchar(100) NOT NULL,
    CHECK(ends_at > starts_at),
    UNIQUE(staff_id,starts_at)
);
-- M3: patient, consent, users and audit (4 tables)
CREATE TABLE dbo.PATIENT (
    patient_id int IDENTITY(9001,1) PRIMARY KEY,
    mr_no AS ('MR-' + CONVERT(varchar(12),patient_id)) PERSISTED,
    full_name nvarchar(120) NOT NULL CHECK(LEN(LTRIM(RTRIM(full_name))) > 0),
    cnic varchar(15) NOT NULL UNIQUE
        CHECK(cnic LIKE '[0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9]' AND LEN(cnic)=15),
    age_at_registration smallint NOT NULL CHECK(age_at_registration BETWEEN 0 AND 130),
    registered_at datetime2 NOT NULL DEFAULT SYSDATETIME(),
    registered_facility_id int NOT NULL REFERENCES dbo.HEALTHCARE_FACILITY(facility_id),
    gender varchar(15) NOT NULL CHECK(gender IN ('Male','Female','Other')),
    blood_group varchar(3) NOT NULL CHECK(blood_group IN ('O+','O-','A+','A-','B+','B-','AB+','AB-')),
    phone varchar(30) NOT NULL,
    district_id int NOT NULL REFERENCES dbo.DISTRICT(district_id),
    allergies nvarchar(500) NOT NULL
);
CREATE TABLE dbo.PATIENT_CONSENT (
    patient_id int PRIMARY KEY REFERENCES dbo.PATIENT(patient_id),
    network_sharing bit NOT NULL DEFAULT 0,
    updated_at datetime2 NOT NULL DEFAULT SYSDATETIME()
);
CREATE TABLE dbo.[SYSTEM_USER] (
    user_id int IDENTITY PRIMARY KEY,
    display_name nvarchar(120) NOT NULL,
    role varchar(40) NOT NULL CHECK(role IN ('System Admin','Doctor','Nurse','Patient','Clerk / Reception',
        'District Health Officer','Paramedic / EMS','Lab Technician','Medical Trainee')),
    staff_id int NULL REFERENCES dbo.MEDICAL_STAFF(staff_id),
    patient_id int NULL REFERENCES dbo.PATIENT(patient_id),
    facility_id int NULL REFERENCES dbo.HEALTHCARE_FACILITY(facility_id),
    district_id int NULL REFERENCES dbo.DISTRICT(district_id),
    CHECK(NOT(staff_id IS NOT NULL AND patient_id IS NOT NULL)),
    CHECK((role='Patient' AND patient_id IS NOT NULL) OR (role<>'Patient' AND patient_id IS NULL))
);
CREATE TABLE dbo.HIPAA_AUDIT_LOG (
    log_id bigint IDENTITY PRIMARY KEY,
    user_id int NOT NULL REFERENCES dbo.[SYSTEM_USER](user_id),
    action nvarchar(80) NOT NULL,
    target nvarchar(300) NOT NULL,
    occurred_at datetime2 NOT NULL DEFAULT SYSDATETIME()
);
-- The audit table's inherited name is NOT a claim of HIPAA compliance.
-- M4: visits, admissions, appointments and consultations (5 tables)
CREATE TABLE dbo.PATIENT_VISIT (
    visit_id int IDENTITY(7001,1) PRIMARY KEY,
    patient_id int NOT NULL REFERENCES dbo.PATIENT(patient_id),
    facility_id int NOT NULL REFERENCES dbo.HEALTHCARE_FACILITY(facility_id),
    visit_type varchar(3) NOT NULL CHECK(visit_type IN ('OPD','IPD')),
    visited_at datetime2 NOT NULL DEFAULT SYSDATETIME(),
    UNIQUE(visit_id,patient_id)
);
CREATE TABLE dbo.OPD_VISIT (
    visit_id int PRIMARY KEY REFERENCES dbo.PATIENT_VISIT(visit_id),
    complaint nvarchar(500) NOT NULL
);
CREATE TABLE dbo.IPD_ADMISSION (
    admission_id int IDENTITY PRIMARY KEY,
    visit_id int NOT NULL UNIQUE,
    patient_id int NOT NULL,
    bed_id int NOT NULL REFERENCES dbo.BED(bed_id),
    admitted_at datetime2 NOT NULL DEFAULT SYSDATETIME(),
    discharged_at datetime2 NULL,
    care_systolic smallint NULL CHECK(care_systolic BETWEEN 40 AND 300),
    care_diastolic smallint NULL CHECK(care_diastolic BETWEEN 20 AND 200),
    care_temperature_f decimal(4,1) NULL CHECK(care_temperature_f BETWEEN 80 AND 115),
    care_notes nvarchar(2000) NULL,
    care_nurse_id int NULL REFERENCES dbo.NURSE(staff_id),
    care_recorded_at datetime2 NULL,
    FOREIGN KEY(visit_id,patient_id) REFERENCES dbo.PATIENT_VISIT(visit_id,patient_id),
    CHECK(discharged_at IS NULL OR discharged_at >= admitted_at),
    CHECK((care_systolic IS NULL AND care_diastolic IS NULL AND care_temperature_f IS NULL
        AND care_notes IS NULL AND care_nurse_id IS NULL AND care_recorded_at IS NULL)
        OR (care_systolic IS NOT NULL AND care_diastolic IS NOT NULL AND care_systolic>care_diastolic
        AND care_temperature_f IS NOT NULL AND care_notes IS NOT NULL AND LEN(LTRIM(RTRIM(care_notes)))>0
        AND care_nurse_id IS NOT NULL AND care_recorded_at IS NOT NULL))
);
CREATE UNIQUE INDEX UX_ACTIVE_BED ON dbo.IPD_ADMISSION(bed_id) WHERE discharged_at IS NULL;
CREATE UNIQUE INDEX UX_ACTIVE_PATIENT ON dbo.IPD_ADMISSION(patient_id) WHERE discharged_at IS NULL;
CREATE TABLE dbo.APPOINTMENT (
    appointment_id int IDENTITY(301,1) PRIMARY KEY,
    patient_id int NOT NULL REFERENCES dbo.PATIENT(patient_id),
    doctor_id int NOT NULL REFERENCES dbo.DOCTOR(staff_id),
    facility_id int NOT NULL REFERENCES dbo.HEALTHCARE_FACILITY(facility_id),
    appointment_at datetime2 NOT NULL,
    status varchar(20) NOT NULL DEFAULT 'Scheduled'
        CHECK(status IN ('Scheduled','Confirmed','Completed','Cancelled'))
);
CREATE UNIQUE INDEX UX_DOCTOR_SLOT ON dbo.APPOINTMENT(doctor_id,appointment_at) WHERE status IN ('Scheduled','Confirmed');
CREATE UNIQUE INDEX UX_PATIENT_SLOT ON dbo.APPOINTMENT(patient_id,appointment_at) WHERE status IN ('Scheduled','Confirmed');
CREATE TABLE dbo.CONSULTATION (
    consultation_id int IDENTITY(8001,1) PRIMARY KEY,
    visit_id int NOT NULL REFERENCES dbo.PATIENT_VISIT(visit_id),
    doctor_id int NOT NULL REFERENCES dbo.DOCTOR(staff_id),
    bp_systolic smallint NOT NULL CHECK(bp_systolic BETWEEN 40 AND 300),
    bp_diastolic smallint NOT NULL CHECK(bp_diastolic BETWEEN 20 AND 200),
    temperature_f decimal(4,1) NOT NULL CHECK(temperature_f BETWEEN 80 AND 115),
    notes nvarchar(2000) NOT NULL CHECK(LEN(LTRIM(RTRIM(notes))) > 0),
    recorded_at datetime2 NOT NULL DEFAULT SYSDATETIME(),
    CHECK(bp_systolic > bp_diastolic)
);
-- M5: diagnosis and surveillance (3 tables)
CREATE TABLE dbo.ICD11_DISEASE (
    icd11_code varchar(20) PRIMARY KEY,
    name nvarchar(160) NOT NULL,
    notifiable bit NOT NULL DEFAULT 0
);
CREATE TABLE dbo.DIAGNOSIS (
    diagnosis_id int IDENTITY PRIMARY KEY,
    consultation_id int NOT NULL REFERENCES dbo.CONSULTATION(consultation_id),
    icd11_code varchar(20) NOT NULL REFERENCES dbo.ICD11_DISEASE(icd11_code),
    severity varchar(20) NOT NULL CHECK(severity IN ('Mild','Moderate','Severe','Critical')),
    UNIQUE(consultation_id,icd11_code)
);
CREATE TABLE dbo.OUTBREAK_ALERT (
    alert_id int IDENTITY PRIMARY KEY,
    district_id int NOT NULL REFERENCES dbo.DISTRICT(district_id),
    icd11_code varchar(20) NOT NULL REFERENCES dbo.ICD11_DISEASE(icd11_code),
    cases int NOT NULL CHECK(cases >= 0),
    level varchar(20) NOT NULL CHECK(level IN ('Watch','Outbreak')),
    reported_at datetime2 NOT NULL DEFAULT SYSDATETIME()
);
-- M6: surgery and operation theaters (3 tables)
CREATE TABLE dbo.OPERATION_THEATER (
    theater_id int IDENTITY PRIMARY KEY,
    facility_id int NOT NULL REFERENCES dbo.HOSPITAL(facility_id),
    name nvarchar(100) NOT NULL,
    UNIQUE(facility_id,name)
);
CREATE TABLE dbo.SURGERY (
    surgery_id int IDENTITY PRIMARY KEY,
    admission_id int NOT NULL REFERENCES dbo.IPD_ADMISSION(admission_id),
    theater_id int NOT NULL REFERENCES dbo.OPERATION_THEATER(theater_id),
    procedure_name nvarchar(200) NOT NULL,
    starts_at datetime2 NOT NULL,
    ends_at datetime2 NOT NULL,
    status varchar(20) NOT NULL CHECK(status IN ('Scheduled','Completed','Cancelled')),
    CHECK(ends_at > starts_at)
);
CREATE TABLE dbo.SURGICAL_TEAM (
    surgery_id int NOT NULL REFERENCES dbo.SURGERY(surgery_id),
    staff_id int NOT NULL REFERENCES dbo.MEDICAL_STAFF(staff_id),
    team_role nvarchar(80) NOT NULL,
    PRIMARY KEY(surgery_id,staff_id)
);
-- M7: laboratory catalog and orders (2 tables)
CREATE TABLE dbo.LAB_TEST_CATALOG (
    test_code varchar(20) PRIMARY KEY,
    name nvarchar(160) NOT NULL,
    department nvarchar(100) NOT NULL,
    specimen nvarchar(100) NOT NULL,
    method nvarchar(160) NOT NULL,
    normal_range nvarchar(250) NOT NULL,
    tat_minutes int NOT NULL CHECK(tat_minutes > 0)
);
CREATE TABLE dbo.LAB_ORDER (
    order_id int IDENTITY(1001,1) PRIMARY KEY,
    visit_id int NOT NULL REFERENCES dbo.PATIENT_VISIT(visit_id),
    test_code varchar(20) NOT NULL REFERENCES dbo.LAB_TEST_CATALOG(test_code),
    ordered_by int NOT NULL REFERENCES dbo.DOCTOR(staff_id),
    priority varchar(10) NOT NULL CHECK(priority IN ('Routine','Urgent')),
    ordered_at datetime2 NOT NULL DEFAULT SYSDATETIME(),
    result nvarchar(1000) NULL,
    interpretation nvarchar(80) NULL,
    reference_range nvarchar(250) NOT NULL,
    verified_by int NULL REFERENCES dbo.LAB_TECHNICIAN(staff_id),
    published_at datetime2 NULL,
    status varchar(20) NOT NULL DEFAULT 'Pending' CHECK(status IN ('Pending','Completed')),
    CHECK((status='Pending' AND verified_by IS NULL AND published_at IS NULL AND result IS NULL)
       OR (status='Completed' AND verified_by IS NOT NULL AND published_at IS NOT NULL AND LEN(LTRIM(RTRIM(result))) > 0))
);
-- M8: pharmacy (4 tables)
CREATE TABLE dbo.MEDICATION (
    medication_id int IDENTITY PRIMARY KEY,
    name nvarchar(160) NOT NULL UNIQUE,
    form nvarchar(50) NOT NULL,
    strength nvarchar(50) NOT NULL
);
CREATE TABLE dbo.PRESCRIPTION (
    prescription_id int IDENTITY(501,1) PRIMARY KEY,
    consultation_id int NOT NULL REFERENCES dbo.CONSULTATION(consultation_id),
    status varchar(20) NOT NULL DEFAULT 'Active' CHECK(status IN ('Active','Completed','Cancelled')),
    prescribed_at datetime2 NOT NULL DEFAULT SYSDATETIME()
);
CREATE TABLE dbo.PRESCRIPTION_ITEM (
    prescription_id int NOT NULL REFERENCES dbo.PRESCRIPTION(prescription_id),
    medication_id int NOT NULL REFERENCES dbo.MEDICATION(medication_id),
    dosage nvarchar(200) NOT NULL,
    duration_days int NOT NULL CHECK(duration_days > 0),
    PRIMARY KEY(prescription_id,medication_id)
);
CREATE TABLE dbo.FACILITY_PHARMACY_STOCK (
    facility_id int NOT NULL REFERENCES dbo.HEALTHCARE_FACILITY(facility_id),
    medication_id int NOT NULL REFERENCES dbo.MEDICATION(medication_id),
    quantity int NOT NULL CHECK(quantity >= 0),
    updated_at datetime2 NOT NULL DEFAULT SYSDATETIME(),
    PRIMARY KEY(facility_id,medication_id)
);
-- M9: EMS and transfers (3 tables)
CREATE TABLE dbo.AMBULANCE (
    ambulance_id int IDENTITY PRIMARY KEY,
    facility_id int NOT NULL REFERENCES dbo.HEALTHCARE_FACILITY(facility_id),
    registration varchar(30) NOT NULL UNIQUE,
    care_level varchar(3) NOT NULL CHECK(care_level IN ('ALS','BLS')),
    status varchar(20) NOT NULL DEFAULT 'Available' CHECK(status IN ('Available','Dispatched','Maintenance'))
);
CREATE TABLE dbo.EMERGENCY_DISPATCH (
    dispatch_id int IDENTITY PRIMARY KEY,
    ambulance_id int NOT NULL REFERENCES dbo.AMBULANCE(ambulance_id),
    paramedic_id int NOT NULL REFERENCES dbo.PARAMEDIC_EMS(staff_id),
    dispatched_at datetime2 NOT NULL DEFAULT SYSDATETIME(),
    completed_at datetime2 NULL,
    CHECK(completed_at IS NULL OR completed_at >= dispatched_at)
);
CREATE UNIQUE INDEX UX_ACTIVE_AMBULANCE ON dbo.EMERGENCY_DISPATCH(ambulance_id) WHERE completed_at IS NULL;
CREATE TABLE dbo.PATIENT_TRANSFER (
    transfer_id int IDENTITY(401,1) PRIMARY KEY,
    patient_id int NOT NULL REFERENCES dbo.PATIENT(patient_id),
    from_facility_id int NOT NULL REFERENCES dbo.HEALTHCARE_FACILITY(facility_id),
    to_facility_id int NOT NULL REFERENCES dbo.HEALTHCARE_FACILITY(facility_id),
    dispatch_id int NOT NULL UNIQUE REFERENCES dbo.EMERGENCY_DISPATCH(dispatch_id),
    reason nvarchar(500) NOT NULL CHECK(LEN(LTRIM(RTRIM(reason))) > 0),
    status varchar(20) NOT NULL CHECK(status IN ('In Transit','Completed')),
    CHECK(from_facility_id <> to_facility_id)
);
-- M10: blood, vaccination, insurance and billing (4 tables)
CREATE TABLE dbo.BLOOD_BANK_STOCK (
    stock_id int IDENTITY PRIMARY KEY,
    facility_id int NOT NULL REFERENCES dbo.HEALTHCARE_FACILITY(facility_id),
    blood_group varchar(3) NOT NULL CHECK(blood_group IN ('O+','O-','A+','A-','B+','B-','AB+','AB-')),
    component varchar(20) NOT NULL CHECK(component IN ('Platelets','RBC','Whole Blood','Plasma')),
    units int NOT NULL CHECK(units >= 0),
    updated_at datetime2 NOT NULL DEFAULT SYSDATETIME(),
    UNIQUE(facility_id,blood_group,component)
);
CREATE TABLE dbo.VACCINATION_RECORD (
    vaccination_id int IDENTITY PRIMARY KEY,
    patient_id int NOT NULL REFERENCES dbo.PATIENT(patient_id),
    facility_id int NOT NULL REFERENCES dbo.HEALTHCARE_FACILITY(facility_id),
    vaccine nvarchar(100) NOT NULL,
    dose_no smallint NOT NULL CHECK(dose_no > 0),
    administered_at date NOT NULL,
    UNIQUE(patient_id,vaccine,dose_no)
);
CREATE TABLE dbo.INSURANCE_POLICY (
    policy_id int IDENTITY PRIMARY KEY,
    patient_id int NOT NULL REFERENCES dbo.PATIENT(patient_id),
    card_no varchar(50) NOT NULL UNIQUE,
    annual_limit decimal(12,2) NOT NULL CHECK(annual_limit > 0),
    remaining_balance decimal(12,2) NOT NULL CHECK(remaining_balance >= 0),
    valid_from date NOT NULL,
    valid_until date NOT NULL,
    CHECK(remaining_balance <= annual_limit),
    CHECK(valid_until >= valid_from),
    UNIQUE(patient_id,valid_from)
);
CREATE TABLE dbo.BILLING_INVOICE (
    invoice_id int IDENTITY(1701,1) PRIMARY KEY,
    visit_id int NOT NULL REFERENCES dbo.PATIENT_VISIT(visit_id),
    policy_id int NULL REFERENCES dbo.INSURANCE_POLICY(policy_id),
    total_billed decimal(12,2) NOT NULL CHECK(total_billed > 0),
    covered_amount decimal(12,2) NOT NULL CHECK(covered_amount >= 0),
    patient_payable AS (total_billed-covered_amount) PERSISTED,
    status varchar(20) NOT NULL CHECK(status IN ('Unpaid','Paid','Covered')),
    issued_at datetime2 NOT NULL DEFAULT SYSDATETIME(),
    CHECK(covered_amount <= total_billed),
    CHECK(policy_id IS NOT NULL OR covered_amount=0)
);
-- M11: medical education (5 tables)
CREATE TABLE dbo.MEDICAL_UNIVERSITY (
    university_id int IDENTITY PRIMARY KEY,
    name nvarchar(160) NOT NULL UNIQUE
);
CREATE TABLE dbo.MEDICAL_TRAINEE (
    trainee_id int IDENTITY PRIMARY KEY,
    university_id int NOT NULL REFERENCES dbo.MEDICAL_UNIVERSITY(university_id),
    user_id int NULL REFERENCES dbo.[SYSTEM_USER](user_id),
    reg_no varchar(50) NOT NULL UNIQUE,
    full_name nvarchar(120) NOT NULL,
    category varchar(30) NOT NULL CHECK(category IN ('PG Resident','House Officer'))
);
CREATE TABLE dbo.CLINICAL_ROTATION (
    rotation_id int IDENTITY PRIMARY KEY,
    trainee_id int NOT NULL REFERENCES dbo.MEDICAL_TRAINEE(trainee_id),
    department_id int NOT NULL REFERENCES dbo.DEPARTMENT(department_id),
    supervisor_id int NOT NULL REFERENCES dbo.DOCTOR(staff_id),
    starts_on date NOT NULL,
    ends_on date NOT NULL,
    attendance_percent decimal(5,2) NOT NULL CHECK(attendance_percent BETWEEN 0 AND 100),
    grade varchar(5) NULL,
    status varchar(20) NOT NULL CHECK(status IN ('Active','Completed')),
    CHECK(ends_on >= starts_on),
    UNIQUE(trainee_id,starts_on)
);
CREATE UNIQUE INDEX UX_TRAINEE_USER ON dbo.MEDICAL_TRAINEE(user_id) WHERE user_id IS NOT NULL;
CREATE TABLE dbo.TEACHING_ROUND_SESSION (
    session_id int IDENTITY(201,1) PRIMARY KEY,
    department_id int NOT NULL REFERENCES dbo.DEPARTMENT(department_id),
    supervisor_id int NOT NULL REFERENCES dbo.DOCTOR(staff_id),
    session_date date NOT NULL,
    session_type nvarchar(100) NOT NULL,
    topic nvarchar(500) NOT NULL CHECK(LEN(LTRIM(RTRIM(topic))) > 0),
    duration_minutes int NOT NULL CHECK(duration_minutes BETWEEN 1 AND 1440),
    status varchar(20) NOT NULL CHECK(status IN ('Scheduled','Completed'))
);
CREATE TABLE dbo.TRAINEE_SESSION_LOG (
    log_id int IDENTITY(401,1) PRIMARY KEY,
    trainee_id int NOT NULL REFERENCES dbo.MEDICAL_TRAINEE(trainee_id),
    session_id int NULL REFERENCES dbo.TEACHING_ROUND_SESSION(session_id),
    patient_id int NULL REFERENCES dbo.PATIENT(patient_id),
    icd11_code varchar(20) NULL REFERENCES dbo.ICD11_DISEASE(icd11_code),
    supervisor_id int NOT NULL REFERENCES dbo.DOCTOR(staff_id),
    procedure_notes nvarchar(500) NOT NULL,
    log_date date NOT NULL DEFAULT CONVERT(date,SYSDATETIME()),
    status varchar(30) NOT NULL DEFAULT 'Pending Sign-off' CHECK(status IN ('Pending Sign-off','Verified')),
    CHECK((session_id IS NOT NULL AND patient_id IS NULL AND icd11_code IS NULL)
        OR (session_id IS NULL AND patient_id IS NOT NULL AND icd11_code IS NOT NULL))
);
CREATE INDEX IX_VISIT_PATIENT ON dbo.PATIENT_VISIT(patient_id,facility_id);
CREATE INDEX IX_AUDIT_TIME ON dbo.HIPAA_AUDIT_LOG(occurred_at DESC);
CREATE INDEX IX_LAB_STATUS ON dbo.LAB_ORDER(status,visit_id);
GO
-- Bed occupancy is derived from active admissions, never stored twice.
CREATE VIEW dbo.v_Beds AS
SELECT b.bed_id id, f.facility_id facilityId, f.name facility, d.name dept,
    w.name ward, w.unit_type unitType, b.bed_no bedNo,
    CASE WHEN a.admission_id IS NOT NULL THEN 'Occupied'
         WHEN b.operational_status='Maintenance' THEN 'Maintenance' ELSE 'Available' END status,
    a.patient_id patientId, CASE WHEN b.has_oxygen=1 THEN 'Yes' ELSE 'No' END oxygen
FROM dbo.BED b
JOIN dbo.WARD_UNIT w ON w.ward_id=b.ward_id
JOIN dbo.DEPARTMENT d ON d.department_id=w.department_id
JOIN dbo.HEALTHCARE_FACILITY f ON f.facility_id=d.facility_id
LEFT JOIN dbo.IPD_ADMISSION a ON a.bed_id=b.bed_id AND a.discharged_at IS NULL;
GO
-- Atomic admission: SQL constraints remain a final guard against concurrent clients.
CREATE PROCEDURE dbo.AdmitPatient @patient_id int, @bed_id int, @user_id int
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @facility_id int, @bed_status varchar(20), @visit_id int;
        SELECT @bed_status=b.operational_status, @facility_id=d.facility_id
        FROM dbo.BED b WITH(UPDLOCK,HOLDLOCK)
        JOIN dbo.WARD_UNIT w ON w.ward_id=b.ward_id
        JOIN dbo.DEPARTMENT d ON d.department_id=w.department_id WHERE b.bed_id=@bed_id;
        IF @facility_id IS NULL THROW 50001,'Bed does not exist.',1;
        IF @bed_status<>'Ready' THROW 50001,'Bed is unavailable for admission.',1;
        IF NOT EXISTS(SELECT 1 FROM dbo.PATIENT WHERE patient_id=@patient_id)
            THROW 50001,'Patient does not exist.',1;
        IF EXISTS(SELECT 1 FROM dbo.IPD_ADMISSION WITH(UPDLOCK,HOLDLOCK)
                  WHERE discharged_at IS NULL AND (bed_id=@bed_id OR patient_id=@patient_id))
            THROW 50001,'Bed is occupied or patient already has an active admission.',1;
        INSERT dbo.PATIENT_VISIT(patient_id,facility_id,visit_type) VALUES(@patient_id,@facility_id,'IPD');
        SET @visit_id=CONVERT(int,SCOPE_IDENTITY());
        INSERT dbo.IPD_ADMISSION(visit_id,patient_id,bed_id) VALUES(@visit_id,@patient_id,@bed_id);
        INSERT dbo.HIPAA_AUDIT_LOG(user_id,action,target)
        VALUES(@user_id,'IPD Admission',CONCAT('Patient ',@patient_id,' / bed ',@bed_id));
        COMMIT;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK;
        THROW;
    END CATCH
END;
GO
CREATE PROCEDURE dbo.DischargeBed @bed_id int, @user_id int
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRY
        BEGIN TRANSACTION;
        UPDATE dbo.IPD_ADMISSION SET discharged_at=SYSDATETIME()
        WHERE bed_id=@bed_id AND discharged_at IS NULL;
        IF @@ROWCOUNT=0 THROW 50001,'Bed has no active admission.',1;
        INSERT dbo.HIPAA_AUDIT_LOG(user_id,action,target)
        VALUES(@user_id,'Patient Discharged',CONCAT('Bed ',@bed_id));
        COMMIT;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK;
        THROW;
    END CATCH
END;
GO
CREATE PROCEDURE dbo.IssueBlood @stock_id int, @units int, @user_id int
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRY
        BEGIN TRANSACTION;
        IF @units<=0 THROW 50001,'Units must be positive.',1;
        UPDATE dbo.BLOOD_BANK_STOCK SET units=units-@units, updated_at=SYSDATETIME()
        WHERE stock_id=@stock_id AND units>=@units;
        IF @@ROWCOUNT=0 THROW 50001,'Stock does not exist or has insufficient units.',1;
        INSERT dbo.HIPAA_AUDIT_LOG(user_id,action,target)
        VALUES(@user_id,'Blood Issued',CONCAT(@units,' units / stock ',@stock_id));
        COMMIT;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK;
        THROW;
    END CATCH
END;
GO
CREATE PROCEDURE dbo.CreateInvoice
    @visit_id int, @policy_id int=NULL, @total decimal(12,2), @covered decimal(12,2), @user_id int
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRY
        BEGIN TRANSACTION;
        IF @total<=0 OR @covered<0 OR @covered>@total
            THROW 50001,'Invalid invoice amounts.',1;
        IF @covered>0 AND @policy_id IS NULL THROW 50001,'Coverage requires a policy.',1;
        IF @policy_id IS NOT NULL
        BEGIN
            UPDATE p SET remaining_balance=remaining_balance-@covered
            FROM dbo.INSURANCE_POLICY p WITH(UPDLOCK)
            JOIN dbo.PATIENT_VISIT v ON v.patient_id=p.patient_id AND v.visit_id=@visit_id
            WHERE p.policy_id=@policy_id AND p.remaining_balance>=@covered
                AND CONVERT(date,SYSDATETIME()) BETWEEN p.valid_from AND p.valid_until;
            IF @@ROWCOUNT=0 THROW 50001,'Policy is invalid, expired, belongs to another patient or has insufficient coverage.',1;
        END;
        INSERT dbo.BILLING_INVOICE(visit_id,policy_id,total_billed,covered_amount,status)
        VALUES(@visit_id,@policy_id,@total,@covered,CASE WHEN @total=@covered THEN 'Covered' ELSE 'Unpaid' END);
        INSERT dbo.HIPAA_AUDIT_LOG(user_id,action,target)
        VALUES(@user_id,'Invoice Created',CONCAT('Visit ',@visit_id,' / PKR ',@total));
        COMMIT;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK;
        THROW;
    END CATCH
END;
GO
