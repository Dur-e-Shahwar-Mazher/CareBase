"""Localhost-only CareBase classroom API; Windows authentication to SQL Server."""
import datetime as dt
import decimal
import json
import logging
import re
import secrets
import threading
from contextlib import contextmanager
from http.cookies import SimpleCookie
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlsplit

ROOT = Path(__file__).resolve().parent
LOG = logging.getLogger("carebase")
SCHEMA_TABLES = (
    "PROVINCE DISTRICT HEALTHCARE_FACILITY HOSPITAL TEACHING_HOSPITAL CLINICAL_HOSPITAL CLINIC_BHU "
    "DEPARTMENT WARD_UNIT BED MEDICAL_STAFF DOCTOR NURSE LAB_TECHNICIAN ALLIED_HEALTH_STAFF "
    "PARAMEDIC_EMS SPECIALIZATION DOCTOR_SPECIALIZATION STAFF_SHIFT_ROSTER PATIENT PATIENT_CONSENT "
    "SYSTEM_USER HIPAA_AUDIT_LOG PATIENT_VISIT OPD_VISIT IPD_ADMISSION APPOINTMENT CONSULTATION "
    "ICD11_DISEASE DIAGNOSIS OUTBREAK_ALERT OPERATION_THEATER SURGERY SURGICAL_TEAM LAB_TEST_CATALOG "
    "LAB_ORDER MEDICATION PRESCRIPTION PRESCRIPTION_ITEM FACILITY_PHARMACY_STOCK AMBULANCE "
    "EMERGENCY_DISPATCH PATIENT_TRANSFER BLOOD_BANK_STOCK VACCINATION_RECORD INSURANCE_POLICY "
    "BILLING_INVOICE MEDICAL_UNIVERSITY MEDICAL_TRAINEE CLINICAL_ROTATION TEACHING_ROUND_SESSION "
    "TRAINEE_SESSION_LOG"
).split()
ROLES = {
    "System Admin", "Doctor", "Nurse", "Patient", "Clerk / Reception",
    "District Health Officer", "Paramedic / EMS", "Lab Technician", "Medical Trainee",
}
PERMISSIONS = {
    "admit": {"System Admin", "Doctor", "Nurse", "Clerk / Reception"},
    "discharge": {"System Admin", "Doctor", "Nurse", "Clerk / Reception"},
    "patient": {"System Admin", "Doctor", "Clerk / Reception"},
    "staff": {"System Admin"},
    "consultation": {"Doctor"},
    "transfer": {"System Admin", "Doctor", "Paramedic / EMS"},
    "blood": {"System Admin", "Doctor", "Nurse", "Paramedic / EMS"},
    "lab-result": {"Lab Technician"},
    "appointment": {"Patient", "Clerk / Reception", "System Admin"},
    "consent": {"Patient"},
    "teaching": {"Medical Trainee"},
    "case": {"Medical Trainee"},
    "lab-order": {"Doctor"},
    "prescription": {"Doctor"},
    "invoice": {"System Admin", "Clerk / Reception"},
    "complete-transfer": {"System Admin", "Paramedic / EMS"},
    "care-note": {"Nurse"},
}


class ApiError(Exception):
    def __init__(self, message, status=400):
        super().__init__(message)
        self.status = status


def text(body, key, maximum=200, optional=False):
    value = body.get(key)
    if optional and value is None:
        return None
    if not isinstance(value, str) or not value.strip() or len(value.strip()) > maximum:
        raise ApiError(f"{key} must contain 1-{maximum} characters.")
    return value.strip()


def integer(body, key, minimum=1, maximum=2147483647):
    value = body.get(key)
    if isinstance(value, bool) or not isinstance(value, int) or not minimum <= value <= maximum:
        raise ApiError(f"{key} must be an integer between {minimum} and {maximum}.")
    return value


def choice(body, key, choices):
    value = text(body, key)
    if value not in choices:
        raise ApiError(f"Invalid {key}.")
    return value


def money(body, key):
    value = body.get(key)
    if isinstance(value, bool) or not isinstance(value, (str, int, float)):
        raise ApiError(f"{key} must be a monetary amount.")
    try:
        amount = decimal.Decimal(str(value))
    except decimal.InvalidOperation as exc:
        raise ApiError(f"Invalid {key}.") from exc
    if not amount.is_finite() or not 0 <= amount <= decimal.Decimal("9999999999.99"):
        raise ApiError(f"Invalid {key}.")
    if amount != amount.quantize(decimal.Decimal("0.01")):
        raise ApiError(f"{key} must have at most two decimal places.")
    return amount


def vitals(body):
    bp = text(body, "bp", 10)
    match = re.fullmatch(r"([0-9]{2,3})/([0-9]{2,3})", bp)
    if not match:
        raise ApiError("Blood pressure must use 118/78 format.")
    systolic, diastolic = map(int, match.groups())
    if not 40 <= systolic <= 300 or not 20 <= diastolic <= 200 or systolic <= diastolic:
        raise ApiError("Invalid blood pressure values.")
    temperature = money(body, "temperature")
    if not 80 <= temperature <= 115 or temperature != temperature.quantize(decimal.Decimal("0.1")):
        raise ApiError("Temperature must be 80-115 F with at most one decimal place.")
    return systolic, diastolic, temperature


def rows(connection, query, params=()):
    cursor = connection.cursor()
    try:
        cursor.execute(query, params)
        columns = [col[0] for col in cursor.description]
        return [dict(zip(columns, row)) for row in cursor.fetchall()]
    finally:
        cursor.close()


def execute(connection, query, params=()):
    cursor = connection.cursor()
    try:
        cursor.execute(query, params)
        return cursor.rowcount
    finally:
        cursor.close()


def insert_id(connection, query, params):
    return rows(connection, query, params)[0]["id"]


def audit(connection, user, action, target):
    execute(connection, "INSERT dbo.HIPAA_AUDIT_LOG(user_id,action,target) VALUES(?,?,?)",
            (user["user_id"], action, str(target)[:300]))


def visible_patient_ids(connection, user):
    role = user["role"]
    if role == "Patient":
        return {user["patient_id"]}
    if role == "District Health Officer":
        return set()
    if role == "System Admin":
        query, params = "SELECT patient_id FROM dbo.PATIENT", ()
    elif role == "Nurse":
        query = """SELECT a.patient_id FROM dbo.IPD_ADMISSION a
            JOIN dbo.PATIENT_VISIT v ON v.visit_id=a.visit_id
            WHERE a.discharged_at IS NULL AND v.facility_id=?"""
        params = (user["facility_id"],)
    elif role == "Paramedic / EMS":
        query, params = (
            "SELECT patient_id FROM dbo.PATIENT_CONSENT WHERE network_sharing=1", ())
    else:
        # Local treatment records OR explicit network consent. Trainee and lab
        # clinical datasets are additionally restricted to their own facility.
        query = """SELECT p.patient_id FROM dbo.PATIENT p
            JOIN dbo.PATIENT_CONSENT c ON c.patient_id=p.patient_id
            WHERE p.registered_facility_id=? OR c.network_sharing=1 OR EXISTS(
              SELECT 1 FROM dbo.PATIENT_VISIT v WHERE v.patient_id=p.patient_id AND v.facility_id=?)"""
        params = (user["facility_id"], user["facility_id"])
    return {r["patient_id"] for r in rows(connection, query, params)}


def require_patient(connection, user, patient_id):
    if patient_id not in visible_patient_ids(connection, user):
        raise ApiError("Patient is unavailable under this portal's access rules.", 403)


def require_facility(user, facility_id):
    if user["role"] != "System Admin" and user["facility_id"] != facility_id:
        raise ApiError("This action is restricted to your assigned facility.", 403)


def require_bed(connection, user, bed_id):
    found = rows(connection, "SELECT facilityId FROM dbo.v_Beds WHERE id=?", (bed_id,))
    if not found:
        raise ApiError("Bed not found.", 404)
    require_facility(user, found[0]["facilityId"])


def require_visit(connection, user, visit_id):
    found = rows(connection, "SELECT patient_id,facility_id FROM dbo.PATIENT_VISIT WHERE visit_id=?", (visit_id,))
    if not found:
        raise ApiError("Visit not found.", 404)
    require_patient(connection, user, found[0]["patient_id"])
    require_facility(user, found[0]["facility_id"])
    return found[0]


def lookup(connection, query, params, label):
    found = rows(connection, query, params)
    if not found:
        raise ApiError(f"{label} not found.")
    return found[0]


def create_action(connection, user, action, body):
    if action not in PERMISSIONS:
        raise ApiError("Unknown action.", 404)
    if user["role"] not in PERMISSIONS[action]:
        raise ApiError("Your portal cannot perform this action.", 403)
    uid = user["user_id"]
    if action in {"admit", "discharge"}:
        bed_id = integer(body, "bedId")
        require_bed(connection, user, bed_id)
        if action == "admit":
            patient_id = integer(body, "patientId")
            require_patient(connection, user, patient_id)
            execute(connection, "EXEC dbo.AdmitPatient ?,?,?", (patient_id, bed_id, uid))
        else:
            execute(connection, "EXEC dbo.DischargeBed ?,?", (bed_id, uid))
    elif action == "blood":
        stock_id, units = integer(body, "stockId"), integer(body, "units", 1, 10000)
        stock = lookup(connection, "SELECT facility_id FROM dbo.BLOOD_BANK_STOCK WHERE stock_id=?", (stock_id,), "Stock")
        require_facility(user, stock["facility_id"])
        execute(connection, "EXEC dbo.IssueBlood ?,?,?", (stock_id, units, uid))
    elif action == "patient":
        cnic = text(body, "cnic", 15)
        if not re.fullmatch(r"[0-9]{5}-[0-9]{7}-[0-9]", cnic):
            raise ApiError("CNIC must use 12345-1234567-1 format.")
        district = lookup(connection, "SELECT district_id FROM dbo.DISTRICT WHERE name=?", (text(body, "district", 80),), "District")
        patient_id = insert_id(connection, """INSERT dbo.PATIENT
            (full_name,cnic,age_at_registration,registered_facility_id,gender,blood_group,phone,district_id,allergies)
            OUTPUT inserted.patient_id id VALUES(?,?,?,?,?,?,?,?,?)""",
            (text(body, "name", 120), cnic, integer(body, "age", 0, 130), user["facility_id"],
             choice(body, "gender", {"Male", "Female", "Other"}),
             choice(body, "bloodGroup", {"O+", "O-", "A+", "A-", "B+", "B-", "AB+", "AB-"}),
             text(body, "phone", 30), district["district_id"], text(body, "allergies", 500)))
        execute(connection, "INSERT dbo.PATIENT_CONSENT(patient_id,network_sharing) VALUES(?,0)", (patient_id,))
        audit(connection, user, "Patient Registered", f"Patient {patient_id}")
    elif action == "staff":
        role = choice(body, "role", {"Doctor", "Nurse", "Lab Technician", "Paramedic / EMS", "Allied Health"})
        facility = lookup(connection, "SELECT facility_id FROM dbo.HEALTHCARE_FACILITY WHERE name=?", (text(body, "facility", 160),), "Facility")
        staff_id = insert_id(connection, """INSERT dbo.MEDICAL_STAFF(facility_id,full_name,role,license_no)
            OUTPUT inserted.staff_id id VALUES(?,?,?,?)""",
            (facility["facility_id"], text(body, "name", 120), role, text(body, "license", 50)))
        specialty = text(body, "specialty", 100)
        if role == "Doctor":
            execute(connection, "INSERT dbo.DOCTOR VALUES(?)", (staff_id,))
            spec = rows(connection, "SELECT specialization_id FROM dbo.SPECIALIZATION WHERE name=?", (specialty,))
            spec_id = spec[0]["specialization_id"] if spec else insert_id(connection,
                "INSERT dbo.SPECIALIZATION(name) OUTPUT inserted.specialization_id id VALUES(?)", (specialty,))
            execute(connection, "INSERT dbo.DOCTOR_SPECIALIZATION VALUES(?,?)", (staff_id, spec_id))
            execute(connection, """INSERT dbo.[SYSTEM_USER](display_name,role,staff_id,facility_id)
                VALUES(?,'Doctor',?,?)""", (text(body, "name", 120), staff_id, facility["facility_id"]))
        else:
            table = {"Nurse": "NURSE", "Lab Technician": "LAB_TECHNICIAN",
                     "Paramedic / EMS": "PARAMEDIC_EMS", "Allied Health": "ALLIED_HEALTH_STAFF"}[role]
            execute(connection, f"INSERT dbo.[{table}] VALUES(?,?)", (staff_id, specialty))
        execute(connection, """INSERT dbo.STAFF_SHIFT_ROSTER(staff_id,starts_at,ends_at,label)
            VALUES(?,SYSDATETIME(),DATEADD(hour,8,SYSDATETIME()),'Day Shift')""", (staff_id,))
        audit(connection, user, "Staff Added", f"Staff {staff_id}")
    elif action == "consultation":
        patient_id = integer(body, "patientId")
        require_patient(connection, user, patient_id)
        systolic, diastolic, temperature = vitals(body)
        code = text(body, "icd11", 20)
        lookup(connection, "SELECT icd11_code FROM dbo.ICD11_DISEASE WHERE icd11_code=?", (code,), "Disease code")
        severity = choice(body, "severity", {"Mild", "Moderate", "Severe", "Critical"})
        active = rows(connection, """SELECT v.visit_id FROM dbo.IPD_ADMISSION a
            JOIN dbo.PATIENT_VISIT v ON v.visit_id=a.visit_id
            WHERE a.patient_id=? AND a.discharged_at IS NULL AND v.facility_id=?""", (patient_id, user["facility_id"]))
        if active:
            visit_id = active[0]["visit_id"]
        else:
            visit_id = insert_id(connection, """INSERT dbo.PATIENT_VISIT(patient_id,facility_id,visit_type)
                OUTPUT inserted.visit_id id VALUES(?,?,'OPD')""", (patient_id, user["facility_id"]))
            execute(connection, "INSERT dbo.OPD_VISIT VALUES(?,?)", (visit_id, "Clinical consultation"))
        consultation_id = insert_id(connection, """INSERT dbo.CONSULTATION
            (visit_id,doctor_id,bp_systolic,bp_diastolic,temperature_f,notes)
            OUTPUT inserted.consultation_id id VALUES(?,?,?,?,?,?)""",
            (visit_id, user["staff_id"], systolic, diastolic, temperature, text(body, "notes", 2000)))
        execute(connection, "INSERT dbo.DIAGNOSIS(consultation_id,icd11_code,severity) VALUES(?,?,?)",
                (consultation_id, code, severity))
        audit(connection, user, "Consultation Saved", f"Consultation {consultation_id}")
    elif action == "lab-result":
        order_id = integer(body, "orderId")
        order = lookup(connection, """SELECT v.facility_id FROM dbo.LAB_ORDER l
            JOIN dbo.PATIENT_VISIT v ON v.visit_id=l.visit_id WHERE l.order_id=?""", (order_id,), "Order")
        require_facility(user, order["facility_id"])
        flag = choice(body, "flag", {"Reactive / Positive", "Non-Reactive / Normal", "Elevated / Abnormal"})
        count = execute(connection, """UPDATE dbo.LAB_ORDER SET result=?,interpretation=?,verified_by=?,
            published_at=SYSDATETIME(),status='Completed' WHERE order_id=? AND status='Pending'""",
            (text(body, "result", 1000), flag, user["staff_id"], order_id))
        if count != 1:
            raise ApiError("This order has already been published.", 409)
        audit(connection, user, "Lab Result Published", f"Order {order_id}")
    elif action == "appointment":
        patient_id = user["patient_id"] if user["role"] == "Patient" else integer(body, "patientId")
        require_patient(connection, user, patient_id)
        doctor = lookup(connection, """SELECT s.staff_id,s.facility_id FROM dbo.MEDICAL_STAFF s
            JOIN dbo.DOCTOR d ON d.staff_id=s.staff_id WHERE s.staff_id=?""",
            (integer(body, "doctorId"),), "Doctor")
        facility = lookup(connection, "SELECT facility_id FROM dbo.HEALTHCARE_FACILITY WHERE name=?",
                          (text(body, "facility", 160),), "Facility")
        if doctor["facility_id"] != facility["facility_id"]:
            raise ApiError("Selected doctor does not work at the selected hospital.")
        if user["role"] != "Patient":
            require_facility(user, facility["facility_id"])
        try:
            when = dt.datetime.strptime(text(body, "date", 10) + " " + text(body, "slot", 10), "%Y-%m-%d %I:%M %p")
        except ValueError as exc:
            raise ApiError("Invalid appointment date or time.") from exc
        if when <= dt.datetime.now():
            raise ApiError("Appointments must be in the future.")
        appointment_id = insert_id(connection, """INSERT dbo.APPOINTMENT(patient_id,doctor_id,facility_id,appointment_at)
            OUTPUT inserted.appointment_id id VALUES(?,?,?,?)""",
            (patient_id, doctor["staff_id"], facility["facility_id"], when))
        audit(connection, user, "Appointment Booked", f"Appointment {appointment_id}")
    elif action == "consent":
        if not isinstance(body.get("shared"), bool):
            raise ApiError("shared must be true or false.")
        execute(connection, "UPDATE dbo.PATIENT_CONSENT SET network_sharing=?,updated_at=SYSDATETIME() WHERE patient_id=?",
                (body["shared"], user["patient_id"]))
        audit(connection, user, "Consent Updated", "Authorized" if body["shared"] else "Restricted")
    elif action == "transfer":
        patient_id = integer(body, "patientId")
        require_patient(connection, user, patient_id)
        origin = lookup(connection, "SELECT facility_id FROM dbo.HEALTHCARE_FACILITY WHERE name=?", (text(body, "from", 160),), "Origin")
        destination = lookup(connection, "SELECT facility_id FROM dbo.HEALTHCARE_FACILITY WHERE name=?", (text(body, "to", 160),), "Destination")
        require_facility(user, origin["facility_id"])
        if origin["facility_id"] == destination["facility_id"]:
            raise ApiError("Origin and destination must differ.")
        ambulance = lookup(connection, """SELECT ambulance_id,facility_id FROM dbo.AMBULANCE
            WHERE registration + ' (' + care_level + ')'=?""", (text(body, "ambulance", 50),), "Ambulance")
        if ambulance["facility_id"] != origin["facility_id"]:
            raise ApiError("Choose an ambulance assigned to the origin hospital.")
        count = execute(connection, "UPDATE dbo.AMBULANCE SET status='Dispatched' WHERE ambulance_id=? AND status='Available'",
                        (ambulance["ambulance_id"],))
        if count != 1:
            raise ApiError("Ambulance is not available.", 409)
        paramedic = lookup(connection, """SELECT TOP(1) s.staff_id FROM dbo.MEDICAL_STAFF s
            JOIN dbo.PARAMEDIC_EMS e ON e.staff_id=s.staff_id WHERE s.facility_id=? ORDER BY s.staff_id""",
            (origin["facility_id"],), "Origin facility paramedic")
        dispatch_id = insert_id(connection, """INSERT dbo.EMERGENCY_DISPATCH(ambulance_id,paramedic_id)
            OUTPUT inserted.dispatch_id id VALUES(?,?)""", (ambulance["ambulance_id"], paramedic["staff_id"]))
        transfer_id = insert_id(connection, """INSERT dbo.PATIENT_TRANSFER
            (patient_id,from_facility_id,to_facility_id,dispatch_id,reason,status)
            OUTPUT inserted.transfer_id id VALUES(?,?,?,?,?,'In Transit')""",
            (patient_id, origin["facility_id"], destination["facility_id"], dispatch_id, text(body, "reason", 500)))
        audit(connection, user, "Transfer Dispatched", f"Transfer {transfer_id}")
    elif action == "complete-transfer":
        transfer_id = integer(body, "transferId")
        transfer = lookup(connection, """SELECT t.from_facility_id,t.dispatch_id,e.ambulance_id
            FROM dbo.PATIENT_TRANSFER t JOIN dbo.EMERGENCY_DISPATCH e ON e.dispatch_id=t.dispatch_id
            WHERE t.transfer_id=?""", (transfer_id,), "Transfer")
        require_facility(user, transfer["from_facility_id"])
        count = execute(connection, "UPDATE dbo.PATIENT_TRANSFER SET status='Completed' WHERE transfer_id=? AND status='In Transit'",
                        (transfer_id,))
        if count != 1:
            raise ApiError("Transfer is already complete.", 409)
        execute(connection, "UPDATE dbo.EMERGENCY_DISPATCH SET completed_at=SYSDATETIME() WHERE dispatch_id=?",
                (transfer["dispatch_id"],))
        execute(connection, "UPDATE dbo.AMBULANCE SET status='Available' WHERE ambulance_id=?", (transfer["ambulance_id"],))
        audit(connection, user, "Transfer Completed", f"Transfer {transfer_id}")
    elif action in {"teaching", "case"}:
        trainee = lookup(connection, "SELECT trainee_id FROM dbo.MEDICAL_TRAINEE WHERE user_id=?", (uid,), "Trainee")
        supervisor = lookup(connection, """SELECT s.staff_id,s.facility_id FROM dbo.MEDICAL_STAFF s
            JOIN dbo.DOCTOR d ON d.staff_id=s.staff_id WHERE s.staff_id=?""",
            (integer(body, "supervisorId"),), "Supervisor")
        require_facility(user, supervisor["facility_id"])
        if action == "teaching":
            department = lookup(connection, "SELECT department_id FROM dbo.DEPARTMENT WHERE name=? AND facility_id=?",
                                (text(body, "department", 100), user["facility_id"]), "Department")
            session_id = insert_id(connection, """INSERT dbo.TEACHING_ROUND_SESSION
                (department_id,supervisor_id,session_date,session_type,topic,duration_minutes,status)
                OUTPUT inserted.session_id id VALUES(?,?,CONVERT(date,SYSDATETIME()),?,?,?,'Completed')""",
                (department["department_id"], supervisor["staff_id"], choice(body, "type",
                 {"Bedside Ward Round", "Grand Round", "Surgery Observation"}), text(body, "topic", 500),
                 integer(body, "durationMinutes", 1, 1440)))
            execute(connection, """INSERT dbo.TRAINEE_SESSION_LOG
                (trainee_id,session_id,supervisor_id,procedure_notes) VALUES(?,?,?,?)""",
                (trainee["trainee_id"], session_id, supervisor["staff_id"], "Attendance logged; awaiting supervisor sign-off"))
            audit(connection, user, "Teaching Round Logged", f"Session {session_id}")
        else:
            patient_id = integer(body, "patientId")
            require_patient(connection, user, patient_id)
            if not rows(connection, "SELECT visit_id FROM dbo.PATIENT_VISIT WHERE patient_id=? AND facility_id=?",
                        (patient_id, user["facility_id"])):
                raise ApiError("Case logs require a patient encounter at your rotation facility.", 403)
            log_id = insert_id(connection, """INSERT dbo.TRAINEE_SESSION_LOG
                (trainee_id,patient_id,icd11_code,supervisor_id,procedure_notes)
                OUTPUT inserted.log_id id VALUES(?,?,?,?,?)""",
                (trainee["trainee_id"], patient_id, text(body, "icd11", 20),
                 supervisor["staff_id"], text(body, "procedure", 500)))
            audit(connection, user, "Case Logged", f"Case {log_id}")
    elif action == "lab-order":
        visit_id = integer(body, "visitId")
        require_visit(connection, user, visit_id)
        catalog = lookup(connection, "SELECT normal_range FROM dbo.LAB_TEST_CATALOG WHERE test_code=?",
                         (text(body, "testCode", 20),), "Test")
        order_id = insert_id(connection, """INSERT dbo.LAB_ORDER
            (visit_id,test_code,ordered_by,priority,reference_range)
            OUTPUT inserted.order_id id VALUES(?,?,?,?,?)""",
            (visit_id, text(body, "testCode", 20), user["staff_id"],
             choice(body, "priority", {"Routine", "Urgent"}), catalog["normal_range"]))
        audit(connection, user, "Lab Ordered", f"Order {order_id}")
    elif action == "prescription":
        consultation_id = integer(body, "consultationId")
        consultation = lookup(connection, "SELECT visit_id,doctor_id FROM dbo.CONSULTATION WHERE consultation_id=?",
                              (consultation_id,), "Consultation")
        require_visit(connection, user, consultation["visit_id"])
        if consultation["doctor_id"] != user["staff_id"]:
            raise ApiError("Prescriptions must use your own consultation.", 403)
        prescription_id = insert_id(connection, """INSERT dbo.PRESCRIPTION(consultation_id)
            OUTPUT inserted.prescription_id id VALUES(?)""", (consultation_id,))
        execute(connection, "INSERT dbo.PRESCRIPTION_ITEM VALUES(?,?,?,?)",
                (prescription_id, integer(body, "medicationId"), text(body, "dosage", 200),
                 integer(body, "durationDays", 1, 365)))
        audit(connection, user, "Prescription Created", f"Prescription {prescription_id}")
    elif action == "invoice":
        visit_id = integer(body, "visitId")
        require_visit(connection, user, visit_id)
        policy_id = None if body.get("policyId") is None else integer(body, "policyId")
        execute(connection, "EXEC dbo.CreateInvoice ?,?,?,?,?",
                (visit_id, policy_id, money(body, "total"), money(body, "covered"), uid))
    elif action == "care-note":
        admission_id = integer(body, "admissionId")
        admission = lookup(connection, """SELECT a.patient_id,v.facility_id FROM dbo.IPD_ADMISSION a
            JOIN dbo.PATIENT_VISIT v ON v.visit_id=a.visit_id WHERE a.admission_id=? AND a.discharged_at IS NULL""",
            (admission_id,), "Active admission")
        require_patient(connection, user, admission["patient_id"])
        require_facility(user, admission["facility_id"])
        systolic, diastolic, temperature = vitals(body)
        count = execute(connection, """UPDATE dbo.IPD_ADMISSION SET care_systolic=?,care_diastolic=?,
            care_temperature_f=?,care_notes=?,care_nurse_id=?,care_recorded_at=SYSDATETIME()
            WHERE admission_id=? AND discharged_at IS NULL""",
            (systolic, diastolic, temperature, text(body, "notes", 2000), user["staff_id"], admission_id))
        if count != 1:
            raise ApiError("Patient was discharged while this form was open.", 409)
        audit(connection, user, "Nursing Care Updated", f"Admission {admission_id}")
    return {"message": "Saved to SQL Server."}


STATE_QUERIES = {
    "facilities": """SELECT f.facility_id id,f.name,f.tier,d.name district,p.name province,f.sector,f.helpline
        FROM dbo.HEALTHCARE_FACILITY f JOIN dbo.DISTRICT d ON d.district_id=f.district_id
        JOIN dbo.PROVINCE p ON p.province_id=d.province_id ORDER BY f.facility_id""",
    "beds": "SELECT * FROM dbo.v_Beds ORDER BY id",
    "staff": """SELECT s.staff_id id,s.full_name name,s.role,f.name facility,s.facility_id facilityId,s.license_no license,s.status,
        COALESCE(spec.name,n.nursing_unit,l.lab_section,e.qualification,a.discipline,'Unassigned') specialty,
        COALESCE(roster.label,'No roster') shift
        FROM dbo.MEDICAL_STAFF s JOIN dbo.HEALTHCARE_FACILITY f ON f.facility_id=s.facility_id
        LEFT JOIN dbo.NURSE n ON n.staff_id=s.staff_id
        LEFT JOIN dbo.LAB_TECHNICIAN l ON l.staff_id=s.staff_id
        LEFT JOIN dbo.PARAMEDIC_EMS e ON e.staff_id=s.staff_id
        LEFT JOIN dbo.ALLIED_HEALTH_STAFF a ON a.staff_id=s.staff_id
        OUTER APPLY(SELECT STRING_AGG(sp.name,', ') name FROM dbo.DOCTOR_SPECIALIZATION ds
          JOIN dbo.SPECIALIZATION sp ON sp.specialization_id=ds.specialization_id WHERE ds.staff_id=s.staff_id) spec
        OUTER APPLY(SELECT TOP(1) label FROM dbo.STAFF_SHIFT_ROSTER r WHERE r.staff_id=s.staff_id ORDER BY starts_at DESC) roster
        ORDER BY s.staff_id""",
    "patients": """SELECT p.patient_id id,p.mr_no mrNo,p.full_name name,p.cnic,
        p.age_at_registration age,p.gender,p.blood_group bloodGroup,p.phone,d.name district,p.allergies,
        COALESCE(i.card_no,'Not enrolled') sehatCard,COALESCE(i.remaining_balance,0) cardBalance,
        c.network_sharing consentShared,i.policy_id policyId,i.annual_limit annualLimit,i.valid_until validUntil
        FROM dbo.PATIENT p JOIN dbo.DISTRICT d ON d.district_id=p.district_id
        JOIN dbo.PATIENT_CONSENT c ON c.patient_id=p.patient_id
        OUTER APPLY(SELECT TOP(1) * FROM dbo.INSURANCE_POLICY i WHERE i.patient_id=p.patient_id
          AND CONVERT(date,SYSDATETIME()) BETWEEN i.valid_from AND i.valid_until ORDER BY i.valid_from DESC) i
        ORDER BY p.patient_id""",
    "consultations": """SELECT CONCAT('C-',c.consultation_id) id,c.consultation_id numericId,
        CONCAT('V-',v.visit_id) visitId,v.visit_id numericVisitId,v.patient_id patientId,p.full_name patient,
        s.full_name doctor,s.staff_id doctorId,f.name facility,v.facility_id facilityId,
        CONCAT(c.bp_systolic,'/',c.bp_diastolic) bp,CONCAT(c.temperature_f,' F') temp,
        CONCAT(d.icd11_code,' / ',i.name) icd11,d.severity,c.notes,CONVERT(char(10),c.recorded_at,23) date
        FROM dbo.CONSULTATION c JOIN dbo.PATIENT_VISIT v ON v.visit_id=c.visit_id
        JOIN dbo.PATIENT p ON p.patient_id=v.patient_id JOIN dbo.MEDICAL_STAFF s ON s.staff_id=c.doctor_id
        JOIN dbo.HEALTHCARE_FACILITY f ON f.facility_id=v.facility_id
        JOIN dbo.DIAGNOSIS d ON d.consultation_id=c.consultation_id JOIN dbo.ICD11_DISEASE i ON i.icd11_code=d.icd11_code
        ORDER BY c.recorded_at DESC""",
    "appointments": """SELECT CONCAT('APT-',a.appointment_id) id,a.patient_id patientId,p.full_name patient,
        s.full_name doctor,f.name facility,a.facility_id facilityId,CONVERT(char(10),a.appointment_at,23) date,
        FORMAT(a.appointment_at,'hh:mm tt','en-US') slot,a.status
        FROM dbo.APPOINTMENT a JOIN dbo.PATIENT p ON p.patient_id=a.patient_id
        JOIN dbo.MEDICAL_STAFF s ON s.staff_id=a.doctor_id
        JOIN dbo.HEALTHCARE_FACILITY f ON f.facility_id=a.facility_id ORDER BY a.appointment_at""",
    "labOrders": """SELECT CONCAT('LAB-',l.order_id) id,l.order_id numericId,v.patient_id patientId,p.full_name patient,
        l.test_code testCode,t.name test,t.specimen,s.full_name orderedBy,f.name facility,v.facility_id facilityId,
        l.priority,CASE WHEN l.result IS NULL THEN 'Awaiting assay'
            ELSE CONCAT(l.result,' (',l.interpretation,')') END result,
        l.reference_range referenceRange,COALESCE(tech.full_name,'Not verified') verifiedBy,
        COALESCE(CONVERT(varchar(19),l.published_at,120),'Not published') publishedAt,l.status
        FROM dbo.LAB_ORDER l JOIN dbo.PATIENT_VISIT v ON v.visit_id=l.visit_id
        JOIN dbo.PATIENT p ON p.patient_id=v.patient_id JOIN dbo.LAB_TEST_CATALOG t ON t.test_code=l.test_code
        JOIN dbo.MEDICAL_STAFF s ON s.staff_id=l.ordered_by JOIN dbo.HEALTHCARE_FACILITY f ON f.facility_id=v.facility_id
        LEFT JOIN dbo.MEDICAL_STAFF tech ON tech.staff_id=l.verified_by ORDER BY l.order_id""",
    "labCatalog": """SELECT test_code code,name,department,specimen,method,normal_range normalRange,
        CONCAT(tat_minutes,' mins') tat FROM dbo.LAB_TEST_CATALOG ORDER BY test_code""",
    "prescriptions": """SELECT CONCAT('RX-',r.prescription_id) id,v.patient_id patientId,p.full_name patient,
        s.full_name doctor,v.facility_id facilityId,
        STRING_AGG(m.name,' + ') medication,STRING_AGG(CONCAT(item.dosage,' (',item.duration_days,' days)'),'; ') dosage,r.status
        FROM dbo.PRESCRIPTION r JOIN dbo.CONSULTATION c ON c.consultation_id=r.consultation_id
        JOIN dbo.PATIENT_VISIT v ON v.visit_id=c.visit_id JOIN dbo.PATIENT p ON p.patient_id=v.patient_id
        JOIN dbo.MEDICAL_STAFF s ON s.staff_id=c.doctor_id JOIN dbo.PRESCRIPTION_ITEM item ON item.prescription_id=r.prescription_id
        JOIN dbo.MEDICATION m ON m.medication_id=item.medication_id
        GROUP BY r.prescription_id,v.patient_id,p.full_name,s.full_name,v.facility_id,r.status""",
    "bloodBank": """SELECT b.stock_id numericId,CONCAT('BB-',b.stock_id) id,f.name facility,b.facility_id facilityId,
        b.blood_group [group],b.component,b.units,CONVERT(varchar(19),b.updated_at,120) updated
        FROM dbo.BLOOD_BANK_STOCK b JOIN dbo.HEALTHCARE_FACILITY f ON f.facility_id=b.facility_id ORDER BY b.stock_id""",
    "transfers": """SELECT CONCAT('TRF-',t.transfer_id) id,t.transfer_id numericId,t.patient_id patientId,p.full_name patient,
        f.name [from],dest.name [to],t.from_facility_id fromFacilityId,t.to_facility_id toFacilityId,
        CONCAT(a.registration,' (',a.care_level,')') ambulance,t.reason,t.status
        FROM dbo.PATIENT_TRANSFER t JOIN dbo.PATIENT p ON p.patient_id=t.patient_id
        JOIN dbo.HEALTHCARE_FACILITY f ON f.facility_id=t.from_facility_id
        JOIN dbo.HEALTHCARE_FACILITY dest ON dest.facility_id=t.to_facility_id
        JOIN dbo.EMERGENCY_DISPATCH e ON e.dispatch_id=t.dispatch_id
        JOIN dbo.AMBULANCE a ON a.ambulance_id=e.ambulance_id ORDER BY t.transfer_id DESC""",
    "outbreaks": """SELECT CONCAT('OB-',o.alert_id) id,d.name district,d.district_id districtId,
        p.name province,o.icd11_code icd11,i.name disease,o.cases,o.level
        FROM dbo.OUTBREAK_ALERT o JOIN dbo.DISTRICT d ON d.district_id=o.district_id
        JOIN dbo.PROVINCE p ON p.province_id=d.province_id JOIN dbo.ICD11_DISEASE i ON i.icd11_code=o.icd11_code""",
    "trainees": """SELECT t.trainee_id numericId,t.user_id userId,t.reg_no regNo,t.full_name name,t.category,
        u.name university,f.name hospital,d.name rotation,
        CONCAT(CONVERT(char(10),r.starts_on,23),' - ',CONVERT(char(10),r.ends_on,23)) period,
        s.full_name supervisor,CONCAT(r.attendance_percent,'%') attendance,r.grade,r.status
        FROM dbo.MEDICAL_TRAINEE t JOIN dbo.MEDICAL_UNIVERSITY u ON u.university_id=t.university_id
        JOIN dbo.CLINICAL_ROTATION r ON r.trainee_id=t.trainee_id
        JOIN dbo.DEPARTMENT d ON d.department_id=r.department_id JOIN dbo.HEALTHCARE_FACILITY f ON f.facility_id=d.facility_id
        JOIN dbo.MEDICAL_STAFF s ON s.staff_id=r.supervisor_id ORDER BY r.starts_on DESC""",
    "teachingRounds": """SELECT CONCAT('TR-',r.session_id) id,CONVERT(char(10),r.session_date,23) date,
        r.session_type type,d.name department,d.facility_id facilityId,s.full_name supervisor,r.topic,
        CONCAT(CONVERT(decimal(5,1),r.duration_minutes/60.0),' hrs') duration,r.status
        FROM dbo.TEACHING_ROUND_SESSION r JOIN dbo.DEPARTMENT d ON d.department_id=r.department_id
        JOIN dbo.MEDICAL_STAFF s ON s.staff_id=r.supervisor_id ORDER BY r.session_date DESC""",
    "traineeCaseLogs": """SELECT CONCAT('CL-',l.log_id) id,t.user_id userId,l.patient_id patientId,
        CONVERT(char(10),l.log_date,23) date,CONCAT(p.full_name,' (',p.mr_no,')') patient,
        CONCAT(l.icd11_code,' / ',i.name) icd11,l.procedure_notes [procedure],s.full_name supervisor,l.status
        FROM dbo.TRAINEE_SESSION_LOG l JOIN dbo.MEDICAL_TRAINEE t ON t.trainee_id=l.trainee_id
        JOIN dbo.PATIENT p ON p.patient_id=l.patient_id JOIN dbo.ICD11_DISEASE i ON i.icd11_code=l.icd11_code
        JOIN dbo.MEDICAL_STAFF s ON s.staff_id=l.supervisor_id ORDER BY l.log_date DESC""",
    "auditLog": """SELECT CONCAT('LOG-',l.log_id) id,u.display_name [user],l.action,l.target,
        CONVERT(varchar(19),l.occurred_at,120) time,u.district_id districtId
        FROM dbo.HIPAA_AUDIT_LOG l JOIN dbo.[SYSTEM_USER] u ON u.user_id=l.user_id ORDER BY l.log_id DESC""",
    "invoices": """SELECT CONCAT('INV-',i.invoice_id) id,v.patient_id patientId,v.facility_id facilityId,
        f.name facility,i.total_billed total,i.covered_amount covered,i.patient_payable payable,i.status
        FROM dbo.BILLING_INVOICE i JOIN dbo.PATIENT_VISIT v ON v.visit_id=i.visit_id
        JOIN dbo.HEALTHCARE_FACILITY f ON f.facility_id=v.facility_id ORDER BY i.invoice_id DESC""",
    "visits": """SELECT v.visit_id id,v.patient_id patientId,p.full_name patient,v.facility_id facilityId,
        v.visit_type type,CONVERT(varchar(19),v.visited_at,120) date
        FROM dbo.PATIENT_VISIT v JOIN dbo.PATIENT p ON p.patient_id=v.patient_id ORDER BY v.visit_id DESC""",
    "medications": "SELECT medication_id id,name FROM dbo.MEDICATION ORDER BY name",
    "ambulances": """SELECT ambulance_id id,facility_id facilityId,CONCAT(registration,' (',care_level,')') name,status
        FROM dbo.AMBULANCE ORDER BY ambulance_id""",
    "diseases": "SELECT icd11_code code,name FROM dbo.ICD11_DISEASE ORDER BY name",
    "careNotes": """SELECT a.admission_id id,a.patient_id patientId,p.full_name patient,v.facility_id facilityId,
        b.bed_no bedNo,CASE WHEN a.care_systolic IS NULL THEN 'Not recorded'
            ELSE CONCAT(a.care_systolic,'/',a.care_diastolic) END bp,
        a.care_temperature_f temperature,COALESCE(a.care_notes,'Not recorded') notes,
        COALESCE(s.full_name,'Not recorded') nurse,CONVERT(varchar(19),a.care_recorded_at,120) recordedAt
        FROM dbo.IPD_ADMISSION a JOIN dbo.PATIENT_VISIT v ON v.visit_id=a.visit_id
        JOIN dbo.PATIENT p ON p.patient_id=a.patient_id JOIN dbo.BED b ON b.bed_id=a.bed_id
        LEFT JOIN dbo.MEDICAL_STAFF s ON s.staff_id=a.care_nurse_id WHERE a.discharged_at IS NULL""",
}


def state(connection, user):
    data = {name: rows(connection, query) for name, query in STATE_QUERIES.items()}
    allowed = visible_patient_ids(connection, user)
    data["patients"] = [p for p in data["patients"] if p["id"] in allowed]
    for name in ("consultations", "appointments", "labOrders", "prescriptions",
                 "transfers", "traineeCaseLogs", "invoices", "visits", "careNotes"):
        data[name] = [r for r in data[name] if r["patientId"] in allowed]
    for bed in data["beds"]:
        if bed["patientId"] not in allowed:
            bed["patientId"] = None
    role = user["role"]
    if role == "Patient":
        # No other people's identities or clinical operational datasets in portal.
        for name in ("beds", "transfers", "trainees", "teachingRounds", "traineeCaseLogs", "auditLog", "bloodBank", "outbreaks", "ambulances"):
            data[name] = []
    elif role == "District Health Officer":
        data["outbreaks"] = [r for r in data["outbreaks"] if r["districtId"] == user["district_id"]]
        district = lookup(connection, "SELECT name FROM dbo.DISTRICT WHERE district_id=?", (user["district_id"],), "District")
        data["facilities"] = [f for f in data["facilities"] if f["district"] == district["name"]]
        facility_ids = {f["id"] for f in data["facilities"]}
        data["beds"] = [b for b in data["beds"] if b["facilityId"] in facility_ids]
        data["bloodBank"] = [b for b in data["bloodBank"] if b["facilityId"] in facility_ids]
        data["auditLog"] = [r for r in data["auditLog"] if r["districtId"] == user["district_id"]]
        for log in data["auditLog"]:
            log["target"] = "Record identifier withheld in district portal"
        data["trainees"] = []
    else:
        if role != "System Admin":
            data["auditLog"] = []
        if role in {"Lab Technician", "Medical Trainee", "Nurse", "Clerk / Reception"}:
            for name in ("labOrders", "consultations", "prescriptions", "invoices", "visits", "careNotes"):
                data[name] = [r for r in data[name] if r["facilityId"] == user["facility_id"]]
        if role == "Medical Trainee":
            data["trainees"] = [r for r in data["trainees"] if r["userId"] == user["user_id"] and r["status"] == "Active"]
            data["traineeCaseLogs"] = [r for r in data["traineeCaseLogs"] if r["userId"] == user["user_id"]]
            data["teachingRounds"] = [r for r in data["teachingRounds"] if r["facilityId"] == user["facility_id"]]
    data["currentUser"] = user
    return data


def json_default(value):
    if isinstance(value, decimal.Decimal):
        return float(value)
    if isinstance(value, (dt.datetime, dt.date)):
        return value.isoformat()
    raise TypeError(f"Cannot encode {type(value).__name__}")


def odbc_value(value):
    return "{" + str(value).replace("}", "}}") + "}"


class Database:
    def __init__(self, config):
        import pyodbc
        self.odbc = pyodbc
        self.connection_string = (
            f"DRIVER={odbc_value(config['driver'])};SERVER={odbc_value(config['server'])};"
            f"DATABASE={odbc_value(config['database'])};Trusted_Connection=yes;Encrypt=yes;"
            f"TrustServerCertificate={'yes' if config['trust_server_certificate'] else 'no'};"
        )

    @contextmanager
    def connect(self):
        connection = self.odbc.connect(self.connection_string, timeout=10, autocommit=False)
        connection.timeout = 20
        try:
            # Filtered indexes require these SET options for every DML connection.
            execute(connection, """SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
                SET ANSI_PADDING ON; SET ANSI_WARNINGS ON; SET ARITHABORT ON;
                SET CONCAT_NULL_YIELDS_NULL ON; SET NUMERIC_ROUNDABORT OFF; SET XACT_ABORT ON;""")
            yield connection
            connection.commit()
        except Exception:
            connection.rollback()
            raise
        finally:
            connection.close()


class Handler(BaseHTTPRequestHandler):
    server_version = "CareBaseDemo/1.0"

    def send_json(self, status, data, cookie=None):
        content = json.dumps(data, default=json_default).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(content)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        if cookie:
            self.send_header("Set-Cookie", cookie)
        self.end_headers()
        self.wfile.write(content)

    def user(self, connection):
        cookies = SimpleCookie()
        cookies.load(self.headers.get("Cookie", ""))
        token = cookies.get("carebase_session")
        with self.server.session_lock:
            session = self.server.sessions.get(token.value if token else "")
        if not session or session[1] < dt.datetime.now():
            raise ApiError("Demo session expired. Reload the page.", 401)
        return lookup(connection, "SELECT * FROM dbo.[SYSTEM_USER] WHERE user_id=?", (session[0],), "Demo user")

    def body(self):
        if self.headers.get("X-CareBase") != "1" or self.headers.get("Content-Type", "").split(";")[0] != "application/json":
            raise ApiError("Requests must use the CareBase JSON client.", 403)
        origin = self.headers.get("Origin")
        if origin and origin not in self.server.origins:
            raise ApiError("Cross-origin requests are not allowed.", 403)
        try:
            length = int(self.headers.get("Content-Length", "0"))
        except ValueError as exc:
            raise ApiError("Invalid content length.") from exc
        if not 1 <= length <= 32768:
            raise ApiError("Request body must be 1-32768 bytes.", 413)
        try:
            body = json.loads(self.rfile.read(length))
        except (ValueError, UnicodeDecodeError) as exc:
            raise ApiError("Invalid JSON.") from exc
        if not isinstance(body, dict):
            raise ApiError("JSON body must be an object.")
        return body

    def do_GET(self):
        self.handle_request("GET")

    def do_POST(self):
        self.handle_request("POST")

    def handle_request(self, method):
        try:
            if self.headers.get("Host") not in self.server.hosts:
                raise ApiError("Only localhost requests are allowed.", 403)
            path = urlsplit(self.path).path
            if method == "GET" and path in {"/", "/app.js"}:
                filename = "index.html" if path == "/" else "app.js"
                content = (ROOT / "static" / filename).read_bytes()
                self.send_response(200)
                self.send_header("Content-Type", "text/html; charset=utf-8" if path == "/" else "text/javascript; charset=utf-8")
                self.send_header("Content-Length", str(len(content)))
                self.send_header("Cache-Control", "no-store")
                self.send_header("X-Content-Type-Options", "nosniff")
                self.end_headers()
                self.wfile.write(content)
                return
            if method == "GET" and path == "/api/health":
                with self.server.database.connect() as connection:
                    rows(connection, "SELECT 1 ok")
                self.send_json(200, {"database": "connected"})
                return
            with self.server.database.connect() as connection:
                if method == "POST" and path == "/api/session":
                    body = self.body()
                    role = choice(body, "role", ROLES)
                    if role == "Doctor" and body.get("doctorId") is not None:
                        user = lookup(connection, "SELECT TOP(1) * FROM dbo.[SYSTEM_USER] WHERE role=? AND staff_id=? ORDER BY user_id",
                                      (role, integer(body, "doctorId")), "Doctor portal")
                    else:
                        user = lookup(connection, "SELECT TOP(1) * FROM dbo.[SYSTEM_USER] WHERE role=? ORDER BY user_id",
                                      (role,), "Demo portal")
                    token = secrets.token_urlsafe(32)
                    with self.server.session_lock:
                        now = dt.datetime.now()
                        self.server.sessions = {key: value for key, value in self.server.sessions.items() if value[1] > now}
                        self.server.sessions[token] = (user["user_id"], now + dt.timedelta(hours=8))
                    self.send_json(200, {"user": user}, f"carebase_session={token}; HttpOnly; SameSite=Strict; Path=/; Max-Age=28800")
                    return
                user = self.user(connection)
                if method == "GET" and path == "/api/state":
                    self.send_json(200, state(connection, user))
                    return
                if method == "GET" and path.startswith("/api/schema/"):
                    if user["role"] != "System Admin":
                        raise ApiError("Schema explorer requires the admin demo portal.", 403)
                    table = path.rsplit("/", 1)[-1]
                    if table not in SCHEMA_TABLES:
                        raise ApiError("Unknown table.", 404)
                    columns = rows(connection, """SELECT c.name,t.name type,c.max_length bytes,c.is_nullable nullable,
                        c.is_identity identityColumn FROM sys.columns c JOIN sys.types t ON t.user_type_id=c.user_type_id
                        WHERE c.object_id=OBJECT_ID(?) ORDER BY c.column_id""", ("dbo." + table,))
                    sample = rows(connection, f"SELECT TOP(100) * FROM dbo.[{table}]")
                    self.send_json(200, {"columns": columns, "rows": sample})
                    return
                if method == "POST" and path.startswith("/api/actions/"):
                    result = create_action(connection, user, path.rsplit("/", 1)[-1], self.body())
                    # Commit before acknowledging a mutation to the browser.
                    connection.commit()
                    self.send_json(200, result)
                    return
                raise ApiError("Route not found.", 404)
        except ApiError as exc:
            LOG.warning("%s %s: %s", method, self.path, exc)
            self.send_json(exc.status, {"error": str(exc)})
        except self.server.database.odbc.Error as exc:
            LOG.exception("SQL operation failed")
            message = str(exc)
            if "50001" in message:
                found = re.search(r"\[SQL Server\](.*?)(?:\s+\(50001\))", message)
                public = found.group(1) if found else "Database rejected this operation. See the server terminal."
                self.send_json(409, {"error": public})
            elif any(code in message for code in ("2601", "2627")):
                self.send_json(409, {"error": "Duplicate CNIC/license, occupied bed, active admission or conflicting appointment slot."})
            elif any(code in message for code in ("547", "515", "2628", "8115")):
                self.send_json(400, {"error": "Invalid reference or value. Check your input; details are in the server terminal."})
            else:
                self.send_json(503, {"error": "SQL Server operation failed. Check the server terminal and database connection."})
        except (OSError, TypeError, ValueError, KeyError) as exc:
            LOG.exception("Application request failed")
            self.send_json(500, {"error": "Application error. See the server terminal."})


def main():
    logging.basicConfig(level=logging.INFO, format="%(levelname)s %(message)s")
    config_path = ROOT / "config.json"
    if not config_path.exists():
        raise SystemExit("Copy config.example.json to config.json and set the SSMS server name, or use start.ps1.")
    config = json.loads(config_path.read_text(encoding="utf-8-sig"))
    port = config["port"]
    if isinstance(port, bool) or not isinstance(port, int) or not 1024 <= port <= 65535:
        raise SystemExit("config.json port must be an integer between 1024 and 65535.")
    if not isinstance(config.get("trust_server_certificate"), bool):
        raise SystemExit("config.json trust_server_certificate must be true or false.")
    try:
        database = Database(config)
    except ImportError as exc:
        raise SystemExit("Install dependencies: py -3 -m pip install -r requirements.txt (prefer start.ps1's virtual environment).") from exc
    try:
        with database.connect() as connection:
            tables = rows(connection, "SELECT name FROM sys.tables WHERE schema_id=SCHEMA_ID('dbo')")
            actual = {r["name"] for r in tables}
            missing = set(SCHEMA_TABLES) - actual
            if missing:
                raise SystemExit("Run sql\\01_schema.sql in SSMS. Missing tables: " + ", ".join(sorted(missing)))
            if not rows(connection, "SELECT TOP(1) user_id FROM dbo.[SYSTEM_USER]"):
                raise SystemExit("Run sql\\02_seed.sql in SSMS before starting the demo.")
    except database.odbc.Error as exc:
        LOG.exception("Startup database connection failed")
        raise SystemExit("Cannot connect. Ensure SQL Server ENGINE is running and config.json server matches SSMS.") from exc
    server = ThreadingHTTPServer(("127.0.0.1", port), Handler)
    server.database = database
    server.sessions = {}
    server.session_lock = threading.Lock()
    server.hosts = {f"localhost:{port}", f"127.0.0.1:{port}"}
    server.origins = {f"http://{host}" for host in server.hosts}
    LOG.info("CLASSROOM DEMO ONLY: http://localhost:%s -- Ctrl+C to stop", port)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        LOG.info("Stopping CareBase.")
    finally:
        server.server_close()


if __name__ == "__main__":
    main()
