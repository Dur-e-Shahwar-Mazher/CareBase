# CareBase database design

Database: **CareBase**, SQL Server, default schema **dbo**.

## All 52 tables

### M1. Geography and facilities -- 10

1. `PROVINCE`: province names.
2. `DISTRICT`: districts belonging to provinces.
3. `HEALTHCARE_FACILITY`: facility registry, district, tier and sector.
4. `HOSPITAL`: hospital subtype of facility.
5. `TEACHING_HOSPITAL`: teaching subtype of hospital.
6. `CLINICAL_HOSPITAL`: clinical-service subtype of hospital.
7. `CLINIC_BHU`: clinic/basic-health-unit subtype of facility.
8. `DEPARTMENT`: departments within facilities.
9. `WARD_UNIT`: wards within departments.
10. `BED`: ward beds, oxygen and operational availability.

### M2. Staff and duty roster -- 9

11. `MEDICAL_STAFF`: staff identities, assigned facility, role and license.
12. `DOCTOR`: doctor subtype.
13. `NURSE`: nurse subtype and nursing unit.
14. `LAB_TECHNICIAN`: technician subtype and lab section.
15. `ALLIED_HEALTH_STAFF`: allied staff subtype and discipline.
16. `PARAMEDIC_EMS`: paramedic subtype and qualification.
17. `SPECIALIZATION`: medical specialty catalog.
18. `DOCTOR_SPECIALIZATION`: doctor/specialty many-to-many bridge.
19. `STAFF_SHIFT_ROSTER`: staff shift intervals.

### M3. Patient and privacy -- 4

20. `PATIENT`: patient identity, demographics and registration facility.
21. `PATIENT_CONSENT`: current network-sharing permission for a patient.
22. `SYSTEM_USER`: demo portal identity linked to staff or patient, with scope.
23. `HIPAA_AUDIT_LOG`: successful mutation actor, action, target and timestamp.

`SYSTEM_USER` is a T-SQL reserved word and is bracketed in executable SQL.

### M4. OPD, IPD and encounters -- 5

24. `PATIENT_VISIT`: patient encounter at a facility.
25. `OPD_VISIT`: outpatient encounter details.
26. `IPD_ADMISSION`: bed assignment, admission/discharge and latest nursing observation.
27. `APPOINTMENT`: patient, doctor, facility, date/time and status.
28. `CONSULTATION`: doctor encounter, BP, temperature and clinical notes.

### M5. Disease surveillance -- 3

29. `ICD11_DISEASE`: demonstration disease-code catalog.
30. `DIAGNOSIS`: diagnoses and severity associated with consultations.
31. `OUTBREAK_ALERT`: reported district case counts and alert level.

### M6. Surgery and operation theaters -- 3

32. `OPERATION_THEATER`: operating theaters at hospitals.
33. `SURGERY`: admission-linked procedure, theater and scheduled interval.
34. `SURGICAL_TEAM`: surgery/staff bridge with team role.

### M7. Laboratory -- 2

35. `LAB_TEST_CATALOG`: specimen, method, reference range and turnaround minutes.
36. `LAB_ORDER`: visit-linked order and its verified published result.

### M8. Pharmacy -- 4

37. `MEDICATION`: medication catalog.
38. `PRESCRIPTION`: consultation-linked prescription header.
39. `PRESCRIPTION_ITEM`: prescription/medication bridge with dosage and duration.
40. `FACILITY_PHARMACY_STOCK`: facility/medication bridge with quantity.

### M9. EMS and referrals -- 3

41. `AMBULANCE`: assigned facility, vehicle registration, level and availability.
42. `EMERGENCY_DISPATCH`: ambulance assignment to a paramedic with lifecycle times.
43. `PATIENT_TRANSFER`: patient, origin, destination and dispatch linkage.

### M10. Blood, vaccination and billing -- 4

44. `BLOOD_BANK_STOCK`: inventory by facility, blood group and component.
45. `VACCINATION_RECORD`: administered patient vaccine and dose.
46. `INSURANCE_POLICY`: patient policy limit, current balance and validity.
47. `BILLING_INVOICE`: visit-linked amounts, optional coverage and payable.

### M11. Medical education -- 5

48. `MEDICAL_UNIVERSITY`: university catalog.
49. `MEDICAL_TRAINEE`: trainee identity, university and optional portal linkage.
50. `CLINICAL_ROTATION`: trainee posting, department, supervisor and assessment.
51. `TEACHING_ROUND_SESSION`: supervised department teaching session.
52. `TRAINEE_SESSION_LOG`: trainee attendance OR supervised patient case.

## Principal relationships

- Province **1:N** District **1:N** Facility **1:N** Department **1:N** Ward **1:N** Bed.
- Facility **1:N** Staff; Doctor **M:N** Specialization through `DOCTOR_SPECIALIZATION`.
- Patient **1:N** Visit; Visit **1:N** Consultation; Consultation **1:N** Diagnosis.
- Patient **1:1** current consent; Patient **1:N** historical admissions and policies.
- Bed **1:N** historical admissions, but at most **one active admission**.
- Consultation **1:N** Prescriptions; Prescription **M:N** Medications through items.
- Visit **1:N** Lab Orders; Lab Order **N:1** Catalog Test.
- Ambulance **1:N** Dispatch; Dispatch **1:1** Transfer in this simplified workflow.
- Patient **1:N** Vaccinations; Visit **1:N** Invoices; Policy **1:N** Invoices.
- University **1:N** Trainees; Trainee **1:N** Rotations and session/case logs.
- Surgery **M:N** Staff through `SURGICAL_TEAM`.

Subtype tables share their primary key with their parent. Parent FKs guarantee
that a subtype cannot exist without its parent; the API creates the appropriate
staff subtype in the same transaction. Hospital subtype selection and staff
role/subtype consistency must also be maintained when editing directly in SSMS.

## Normalization and intentional simplifications

The design uses atomic columns, primary keys, foreign keys and bridge tables.
Display names such as facility, doctor and patient are produced with joins rather
than copied into appointment, consultation or transfer rows. BP is split into
systolic and diastolic numeric values; prescription medications are separate rows.
Province is not duplicated in district-dependent records.

It follows 3NF-oriented modeling, but is **not a formal proof of 3NF for every
business dependency**. Useful classroom simplifications are explicit:

- Admission retains `patient_id` as a constraint-enforced copy of the visit's
  patient so SQL Server can enforce a filtered unique active-patient index.
  A composite FK prevents these values from disagreeing.
- Remaining insurance balance and pharmacy/blood quantities are maintained
  aggregates. Invoice coverage uses a transactional procedure to keep balance
  changes atomic; this is not a full financial ledger.
- Lab order reference range is an intentional historical snapshot so a later
  catalog change does not rewrite a published report's reference interval.
- Nurse fields represent the **latest** observation per admission, not a history
  of every nursing event. Longitudinal vitals would require additional event tables.
- Patient age is the supplied **age at registration**, not a fabricated birth date.
- Allergies remain a free-text field inherited from the supplied registration form;
  a structured allergy catalog/bridge would require additional tables.
- Outbreak counts are reported figures, not automatically counted diagnoses.
- Roster intervals are stored, but `On Duty` is a manually managed demonstration
  status, not an automatically computed workforce scheduling system.

## Integrity rules and transactions

All 52 tables have primary keys. Important unique constraints cover CNIC, facility
names, staff licenses, blood-stock combinations and medication names.

Filtered unique indexes enforce:

- one active patient per bed;
- one active bed per patient;
- no duplicate active doctor/time slot;
- no duplicate active patient/time slot;
- one active dispatch per ambulance;
- unique non-null trainee portal linkage, while allowing multiple trainees without users.

CHECK constraints validate statuses, blood groups, BP/temperature bounds,
positive quantities/durations, nonnegative inventory, invoice totals and date order.
Foreign keys prevent orphan records. Historical clinical records are not cascaded away.

Stored procedures:

- `AdmitPatient`: locks availability, creates visit/admission and writes audit atomically.
- `DischargeBed`: closes the active admission and writes audit atomically.
- `IssueBlood`: guarded stock decrement and audit in one transaction.
- `CreateInvoice`: validates policy ownership/validity/balance, deducts coverage,
  stores invoice and writes audit in one transaction.

Every API mutation uses a connection transaction; failure rolls back its writes.
API checks additionally enforce facility scope, doctor ownership, appointment
doctor/facility match and origin ambulance assignment. These application rules
must be observed when editing tables manually.

## Interface compatibility changes

- Medical record numbers use stable `MR-9001`-style identity-derived values,
  replacing the mockup's hand-built `MR-2026-0001` strings.
- New IDs and timestamps come from SQL Server rather than array lengths or fixed dates.
- Patient identity is tied to the seeded `SYSTEM_USER.patient_id`, never array position.
- Staff/doctor/supervisor and patient selections send identifiers, avoiding
  ambiguity when two people share a name.
- New patient gender and phone are entered instead of invented defaults.
- Insurance and invoices are real SQL records, not a hardcoded billing row.
- Nursing observations have their own admission fields and never impersonate a doctor.
- The 52-table explorer shows actual metadata and rows rather than existence claims.

## Security and educational scope

The demo uses Windows authentication for SQL Server and parameterized queries.
Schema names are allowlisted, JSON mutation requests require a custom header,
cookies are HttpOnly/SameSite and the listener is restricted to loopback.

Portal switching is intentional unauthenticated impersonation for classroom
demonstration. Production identity, password handling, clinical validation,
regulatory compliance, comprehensive access auditing, immutable billing ledgers,
full inventory histories and real-time nationwide integration are **not** provided.
