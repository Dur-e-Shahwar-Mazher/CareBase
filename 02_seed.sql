USE CareBase;
GO
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_PADDING ON;
SET ANSI_WARNINGS ON;
SET ARITHABORT ON;
SET CONCAT_NULL_YIELDS_NULL ON;
SET NUMERIC_ROUNDABORT OFF;
BEGIN TRANSACTION;
-- Fictional classroom data, not real patient or credential information.
INSERT dbo.PROVINCE(name) VALUES ('ICT'),('Punjab'),('KP');
INSERT dbo.DISTRICT(province_id,name) VALUES(1,'Islamabad'),(2,'Rawalpindi'),(2,'Lahore'),(3,'Peshawar');
INSERT dbo.HEALTHCARE_FACILITY(district_id,name,tier,sector,helpline) VALUES
(1,'PIMS Islamabad','Tertiary Teaching','Public','051-9261170'),
(2,'Holy Family Hospital','Tertiary Teaching','Public','051-9290321'),
(4,'BHU Tarnab Farm','Basic Health Unit','Public','091-2245110'),
(1,'Shifa International Hospital','Specialized Tertiary','Private','051-8464646'),
(2,'DHQ Hospital Rawalpindi','District HQ','Public','051-5556311'),
(3,'Mayo Hospital Lahore','Tertiary Teaching','Public','042-99211129');
INSERT dbo.HOSPITAL(facility_id) VALUES(1001),(1002),(1004),(1005),(1006);
INSERT dbo.TEACHING_HOSPITAL VALUES(1001,'Demo teaching accreditation'),(1002,'Demo teaching accreditation'),(1006,'Demo teaching accreditation');
INSERT dbo.CLINICAL_HOSPITAL VALUES(1004,'Cardiac Sciences'),(1005,'General Medicine');
INSERT dbo.CLINIC_BHU VALUES(1003,'BHU','08:00-16:00');
INSERT dbo.DEPARTMENT(facility_id,name) VALUES
(1001,'Infectious Diseases'),(1001,'Cardiology'),(1002,'Emergency & Trauma'),
(1004,'Cardiac Sciences'),(1005,'General Medicine'),(1006,'Interventional Cardiology');
INSERT dbo.WARD_UNIT(department_id,name,unit_type) VALUES
(1,'Isolation Ward A','Isolation'),(2,'Main CCU','CCU'),(3,'Trauma ICU','ICU'),
(4,'Executive CCU','CCU'),(5,'Medical Ward B','General');
INSERT dbo.BED(ward_id,bed_no,has_oxygen) VALUES
(1,'ISO-01',1),(1,'ISO-02',1),(2,'CCU-01',1),(2,'CCU-02',1),
(3,'ICU-01',1),(3,'ICU-02',1),(4,'SHF-01',1),(5,'DHQ-14',0);
INSERT dbo.MEDICAL_STAFF(facility_id,full_name,role,license_no,status) VALUES
(1001,'Dr. Tariq Mahmood','Doctor','DEMO-PMDC-44512','On Duty'),
(1002,'Dr. Ayesha Siddiqui','Doctor','DEMO-PMDC-51209','On Duty'),
(1001,'Prof. Dr. Kamran Siddiqui','Doctor','DEMO-PMDC-22190','On Duty'),
(1005,'Dr. Hina Pervaiz','Doctor','DEMO-PMDC-48720','On Duty'),
(1001,'Saima Anwar, RN','Nurse','DEMO-PNC-88412','On Duty'),
(1001,'Farhan Javed','Lab Technician','DEMO-LAB-4410','On Duty'),
(1002,'Waqas Abbasi','Paramedic / EMS','DEMO-EMT-774','Dispatched'),
(1001,'Demo Physiotherapist','Allied Health','DEMO-ALLIED-001','On Duty'),
(1006,'Dr. Demo Supervisor','Doctor','DEMO-PMDC-60001','On Duty'),
(1002,'Demo Lab Technician','Lab Technician','DEMO-LAB-60002','On Duty'),
(1001,'Demo PIMS Paramedic','Paramedic / EMS','DEMO-EMT-60003','On Duty'),
(1003,'Demo BHU Paramedic','Paramedic / EMS','DEMO-EMT-60004','Dispatched');
INSERT dbo.DOCTOR VALUES(501),(502),(503),(504),(509);
INSERT dbo.NURSE VALUES(505,'ICU & Isolation Care');
INSERT dbo.LAB_TECHNICIAN VALUES(506,'Hematology & Serology'),(510,'Clinical Chemistry');
INSERT dbo.PARAMEDIC_EMS VALUES(507,'Rescue 1122 ALS'),(511,'Demo ALS'),(512,'Demo ALS');
INSERT dbo.ALLIED_HEALTH_STAFF VALUES(508,'Physiotherapy');
INSERT dbo.SPECIALIZATION(name) VALUES('Infectious Diseases'),('Emergency & Critical Care'),
('Interventional Cardiology'),('Internal Medicine');
INSERT dbo.DOCTOR_SPECIALIZATION VALUES(501,1),(502,2),(503,3),(504,4),(509,3);
INSERT dbo.STAFF_SHIFT_ROSTER(staff_id,starts_at,ends_at,label)
SELECT staff_id,DATEADD(hour,8,CONVERT(datetime2,CONVERT(date,SYSDATETIME()))),
DATEADD(hour,16,CONVERT(datetime2,CONVERT(date,SYSDATETIME()))),'Morning (08:00-16:00)'
FROM dbo.MEDICAL_STAFF;
INSERT dbo.PATIENT(full_name,cnic,age_at_registration,registered_facility_id,gender,blood_group,phone,district_id,allergies) VALUES
('Bilal Ahmed','61101-0000001-1',34,1001,'Male','O+','0300-0000001',1,'Penicillin'),
('Sana Bibi','37405-0000002-2',38,1002,'Female','B-','0300-0000002',2,'None'),
('Fatima Batool','61101-0000003-3',29,1001,'Female','A+','0300-0000003',1,'None'),
('Adnan Qureshi','37405-0000004-4',48,1001,'Male','B+','0300-0000004',2,'Aspirin');
INSERT dbo.PATIENT_CONSENT(patient_id,network_sharing) VALUES(9001,1),(9002,1),(9003,1),(9004,0);
INSERT dbo.[SYSTEM_USER](display_name,role,staff_id,patient_id,facility_id,district_id) VALUES
('Nadia Farooq','System Admin',NULL,NULL,1001,1),
('Dr. Tariq Mahmood','Doctor',501,NULL,1001,1),
('Saima Anwar, RN','Nurse',505,NULL,1001,1),
('Bilal Ahmed','Patient',NULL,9001,NULL,1),
('Imran Khalid','Clerk / Reception',NULL,NULL,1001,1),
('Dr. Salman Qureshi','District Health Officer',NULL,NULL,NULL,1),
('Waqas Abbasi','Paramedic / EMS',507,NULL,1002,2),
('Farhan Javed','Lab Technician',506,NULL,1001,1),
('Dr. Zainab Riaz','Medical Trainee',NULL,NULL,1001,1),
('Dr. Ayesha Siddiqui','Doctor',502,NULL,1002,2),
('Prof. Dr. Kamran Siddiqui','Doctor',503,NULL,1001,1),
('Dr. Hina Pervaiz','Doctor',504,NULL,1005,2),
('Dr. Demo Supervisor','Doctor',509,NULL,1006,3);
INSERT dbo.PATIENT_VISIT(patient_id,facility_id,visit_type,visited_at) VALUES
(9001,1001,'IPD',DATEADD(day,-3,SYSDATETIME())),
(9002,1002,'IPD',DATEADD(day,-3,SYSDATETIME())),
(9003,1001,'OPD',DATEADD(day,-2,SYSDATETIME())),
(9004,1001,'IPD',DATEADD(day,-2,SYSDATETIME()));
INSERT dbo.OPD_VISIT VALUES(7003,'Fever assessment');
INSERT dbo.IPD_ADMISSION(visit_id,patient_id,bed_id,admitted_at) VALUES
(7001,9001,1,DATEADD(day,-3,SYSDATETIME())),
(7002,9002,5,DATEADD(day,-3,SYSDATETIME())),
(7004,9004,4,DATEADD(day,-2,SYSDATETIME()));
INSERT dbo.APPOINTMENT(patient_id,doctor_id,facility_id,appointment_at,status) VALUES
(9001,501,1001,DATEADD(minute,630,CONVERT(datetime2,DATEADD(day,1,CONVERT(date,SYSDATETIME())))),'Scheduled'),
(9003,504,1005,DATEADD(minute,675,CONVERT(datetime2,DATEADD(day,2,CONVERT(date,SYSDATETIME())))),'Confirmed');
-- Codes are sample labels inherited from the mockup, not a validated clinical catalog.
INSERT dbo.ICD11_DISEASE VALUES
('1D2Z','Dengue Fever',1),('BA41','Acute Myocardial Infarction',0),
('1B10','Pulmonary Tuberculosis',1),('CA40','Pneumonia',1),('1D21','Severe Dengue',1);
INSERT dbo.CONSULTATION(visit_id,doctor_id,bp_systolic,bp_diastolic,temperature_f,notes,recorded_at) VALUES
(7001,501,105,70,103.4,'Demo fever assessment; admitted to ISO-01.',DATEADD(day,-3,SYSDATETIME())),
(7002,502,150,95,98.6,'Demo cardiac assessment in Trauma ICU.',DATEADD(day,-3,SYSDATETIME())),
(7004,503,162,100,98.4,'Demo post-procedure monitoring in Main CCU.',DATEADD(day,-2,SYSDATETIME()));
INSERT dbo.DIAGNOSIS(consultation_id,icd11_code,severity) VALUES
(8001,'1D2Z','Severe'),(8002,'BA41','Critical'),(8003,'BA41','Severe');
INSERT dbo.OUTBREAK_ALERT(district_id,icd11_code,cases,level) VALUES
(1,'1D2Z',142,'Outbreak'),(2,'1D21',218,'Outbreak'),(4,'1B10',64,'Watch');
INSERT dbo.OPERATION_THEATER(facility_id,name) VALUES(1001,'Main OT 1');
INSERT dbo.SURGERY(admission_id,theater_id,procedure_name,starts_at,ends_at,status)
VALUES(3,1,'Demo angioplasty',DATEADD(day,-2,SYSDATETIME()),DATEADD(hour,2,DATEADD(day,-2,SYSDATETIME())),'Completed');
INSERT dbo.SURGICAL_TEAM VALUES(1,503,'Lead Surgeon'),(1,505,'Nurse');
INSERT dbo.LAB_TEST_CATALOG VALUES
('HEM-01','CBC & Platelet Count','Hematology','EDTA Whole Blood','Automated Flow Cytometry','150,000-450,000 /uL',60),
('SER-09','Dengue NS1 Antigen ELISA','Serology & Virology','Serum','Sandwich ELISA','Non-Reactive (< 0.9 Index)',180),
('BIO-14','High-Sensitivity Troponin-I','Clinical Chemistry','Serum (SST)','Chemiluminescent Immunoassay','< 0.04 ng/mL',45),
('BIO-22','Lipid Profile & HbA1c','Clinical Chemistry','Fasting Serum + EDTA','Enzymatic Colorimetric / HPLC','LDL < 100 mg/dL; HbA1c < 5.7%',240),
('MIC-05','GeneXpert MTB/RIF Assay','Molecular Microbiology','Sputum','Real-Time PCR','Not Detected',120),
('COA-03','PT / INR & APTT Panel','Hematology','Sodium Citrate Plasma','Optical Clot Detection','INR 0.8-1.2; APTT 25-35 sec',90);
INSERT dbo.LAB_ORDER(visit_id,test_code,ordered_by,priority,result,interpretation,reference_range,verified_by,published_at,status) VALUES
(7001,'HEM-01',501,'Urgent','38,000 /uL','Critical Low','150,000-450,000 /uL',506,DATEADD(day,-2,SYSDATETIME()),'Completed'),
(7002,'BIO-14',502,'Urgent','4.2 ng/mL','Elevated','< 0.04 ng/mL',510,DATEADD(day,-2,SYSDATETIME()),'Completed'),
(7003,'SER-09',501,'Urgent',NULL,NULL,'Non-Reactive (< 0.9 Index)',NULL,NULL,'Pending'),
(7004,'BIO-22',503,'Routine',NULL,NULL,'LDL < 100 mg/dL; HbA1c < 5.7%',NULL,NULL,'Pending');
INSERT dbo.MEDICATION(name,form,strength) VALUES
('Paracetamol 500mg','Tablet','500mg'),('IV Ringer Lactate','Infusion','500mL'),('Clopidogrel 75mg','Tablet','75mg');
INSERT dbo.PRESCRIPTION(consultation_id) VALUES(8001),(8003);
INSERT dbo.PRESCRIPTION_ITEM VALUES(501,1,'Demo instructions only',5),(501,2,'Demo IV schedule',2),(502,3,'Demo once daily',30);
INSERT dbo.FACILITY_PHARMACY_STOCK(facility_id,medication_id,quantity) VALUES(1001,1,500),(1001,2,150),(1001,3,200);
INSERT dbo.AMBULANCE(facility_id,registration,care_level,status) VALUES
(1002,'RWP-1122-09','ALS','Available'),(1003,'PSH-1122-04','ALS','Dispatched'),
(1001,'ICT-1122-04','ALS','Available'),(1003,'PSH-1122-18','BLS','Available');
INSERT dbo.EMERGENCY_DISPATCH(ambulance_id,paramedic_id,dispatched_at,completed_at) VALUES
(1,507,DATEADD(day,-3,SYSDATETIME()),DATEADD(hour,1,DATEADD(day,-3,SYSDATETIME()))),
(2,512,DATEADD(hour,-1,SYSDATETIME()),NULL);
INSERT dbo.PATIENT_TRANSFER(patient_id,from_facility_id,to_facility_id,dispatch_id,reason,status) VALUES
(9001,1002,1001,1,'Demo isolation referral','Completed'),
(9002,1003,1002,2,'Demo emergency referral','In Transit');
INSERT dbo.BLOOD_BANK_STOCK(facility_id,blood_group,component,units) VALUES
(1001,'O+','Platelets',24),(1002,'B-','RBC',6),(1001,'O-','Whole Blood',14),(1005,'A+','Platelets',5);
INSERT dbo.VACCINATION_RECORD(patient_id,facility_id,vaccine,dose_no,administered_at)
VALUES(9001,1001,'Demo Hepatitis B',1,CONVERT(date,SYSDATETIME()));
INSERT dbo.INSURANCE_POLICY(patient_id,card_no,annual_limit,remaining_balance,valid_from,valid_until)
SELECT patient_id,CONCAT('DEMO-SSP-',patient_id),1000000,1000000,
DATEFROMPARTS(YEAR(SYSDATETIME()),1,1),DATEFROMPARTS(YEAR(SYSDATETIME())+1,12,31)
FROM dbo.PATIENT;
-- Policy identities are generated by SQL Server and do not necessarily follow
-- patient order. Resolve each policy using the patient linked to the visit.
DECLARE @policy_bilal int, @policy_sana int, @policy_adnan int;
SELECT @policy_bilal=p.policy_id
FROM dbo.INSURANCE_POLICY p JOIN dbo.PATIENT_VISIT v ON v.patient_id=p.patient_id
WHERE v.visit_id=7001;
SELECT @policy_sana=p.policy_id
FROM dbo.INSURANCE_POLICY p JOIN dbo.PATIENT_VISIT v ON v.patient_id=p.patient_id
WHERE v.visit_id=7002;
SELECT @policy_adnan=p.policy_id
FROM dbo.INSURANCE_POLICY p JOIN dbo.PATIENT_VISIT v ON v.patient_id=p.patient_id
WHERE v.visit_id=7004;
IF @policy_bilal IS NULL OR @policy_sana IS NULL OR @policy_adnan IS NULL
    THROW 50003, 'Seed invoice policy lookup failed; check the seed transaction.', 1;
EXEC dbo.CreateInvoice @visit_id=7001,@policy_id=@policy_bilal,@total=35000,@covered=35000,@user_id=1;
EXEC dbo.CreateInvoice @visit_id=7002,@policy_id=@policy_sana,@total=20000,@covered=20000,@user_id=1;
EXEC dbo.CreateInvoice @visit_id=7004,@policy_id=@policy_adnan,@total=135000,@covered=135000,@user_id=1;
INSERT dbo.MEDICAL_UNIVERSITY(name) VALUES
('SZABMU Islamabad'),('Rawalpindi Medical University'),('King Edward Medical University');
INSERT dbo.MEDICAL_TRAINEE(university_id,user_id,reg_no,full_name,category) VALUES
(1,9,'SZABMU-PG-2025-104','Dr. Zainab Riaz','PG Resident'),
(2,NULL,'RMU-HO-2026-219','Dr. Hamza Tariq','House Officer'),
(3,NULL,'KEMU-PG-2025-087','Dr. Iqra Nawaz','PG Resident');
INSERT dbo.CLINICAL_ROTATION(trainee_id,department_id,supervisor_id,starts_on,ends_on,attendance_percent,grade,status)
VALUES
(1,1,501,DATEADD(day,-30,CONVERT(date,SYSDATETIME())),DATEADD(day,60,CONVERT(date,SYSDATETIME())),96.5,'A+','Active'),
(2,3,502,DATEADD(day,-30,CONVERT(date,SYSDATETIME())),DATEADD(day,60,CONVERT(date,SYSDATETIME())),94,'A','Active'),
(3,6,509,DATEADD(day,-30,CONVERT(date,SYSDATETIME())),DATEADD(day,60,CONVERT(date,SYSDATETIME())),98,'A+','Active');
INSERT dbo.TEACHING_ROUND_SESSION(department_id,supervisor_id,session_date,session_type,topic,duration_minutes,status) VALUES
(1,501,DATEADD(day,-2,CONVERT(date,SYSDATETIME())),'Bedside Ward Round','Demo fever case discussion',120,'Completed'),
(2,503,DATEADD(day,-4,CONVERT(date,SYSDATETIME())),'Grand Round','Demo cardiac case discussion',90,'Completed'),
(3,502,DATEADD(day,1,CONVERT(date,SYSDATETIME())),'Mortality & Morbidity Conference','Demo emergency case discussion',90,'Scheduled');
INSERT dbo.TRAINEE_SESSION_LOG(trainee_id,session_id,patient_id,icd11_code,supervisor_id,procedure_notes,status) VALUES
(1,NULL,9001,'1D2Z',501,'Demo supervised monitoring','Verified'),
(1,NULL,9004,'BA41',503,'Demo ECG interpretation','Verified'),
(2,NULL,9002,'BA41',502,'Demo triage assessment','Pending Sign-off'),
(1,201,NULL,NULL,501,'Attended bedside round','Verified');
INSERT dbo.HIPAA_AUDIT_LOG(user_id,action,target) VALUES(1,'Demo Database Initialized','52 tables / fictional records');
COMMIT;
GO
