import copy
import datetime as dt
import decimal
import json
import threading
import unittest
from contextlib import contextmanager
from http.client import HTTPConnection
from unittest.mock import MagicMock, patch

import server


ADMIN = {"user_id": 1, "role": "System Admin", "facility_id": 1001,
         "patient_id": None, "staff_id": None, "district_id": 1, "display_name": "Demo Admin"}
PATIENT = {**ADMIN, "user_id": 4, "role": "Patient", "patient_id": 9001, "facility_id": None}
DOCTOR = {**ADMIN, "user_id": 2, "role": "Doctor", "staff_id": 501}


class ValidationTests(unittest.TestCase):
    def test_integer_rejects_bool_fraction_and_zero_identifier(self):
        for value in (True, 1.2, "2", 0):
            with self.subTest(value=value), self.assertRaises(server.ApiError):
                server.integer({"id": value}, "id")

    def test_money_rejects_nonfinite_and_extra_precision(self):
        for value in ("NaN", "Infinity", "-1", "3.456", None, True):
            with self.subTest(value=value), self.assertRaises(server.ApiError):
                server.money({"total": value}, "total")
        self.assertEqual(server.money({"total": "35.50"}, "total"), decimal.Decimal("35.50"))

    def test_role_cannot_mutate_other_portals(self):
        with self.assertRaises(server.ApiError) as error:
            server.create_action(MagicMock(), PATIENT, "admit", {"bedId": 1, "patientId": 9002})
        self.assertEqual(error.exception.status, 403)

    def test_cnic_requires_exact_format(self):
        with self.assertRaisesRegex(server.ApiError, "CNIC"):
            server.create_action(MagicMock(), ADMIN, "patient", {"cnic": "not-a-cnic"})

    def test_invalid_bp_rejected_before_writes(self):
        connection = MagicMock()
        with patch("server.require_patient"), patch("server.execute") as write:
            for bp in ("120", "70/120", "301/80", "120/10"):
                with self.subTest(bp=bp), self.assertRaises(server.ApiError):
                    server.create_action(connection, DOCTOR, "consultation", {"patientId": 9001, "bp": bp})
            write.assert_not_called()

    def test_patient_identity_cannot_be_overridden_when_booking(self):
        future = (dt.date.today() + dt.timedelta(days=1)).isoformat()
        body = {"patientId": 9002, "doctorId": 501, "facility": "PIMS",
                "date": future, "slot": "11:00 AM"}
        with patch("server.require_patient") as access, patch("server.lookup") as lookup, \
                patch("server.insert_id", return_value=303) as insert, patch("server.audit"):
            lookup.side_effect = [{"staff_id": 501, "facility_id": 1001}, {"facility_id": 1001}]
            server.create_action(MagicMock(), PATIENT, "appointment", body)
            access.assert_called_once()
            self.assertEqual(access.call_args.args[2], 9001)
            self.assertEqual(insert.call_args.args[2][0], 9001)

    def test_appointment_doctor_must_match_hospital(self):
        with patch("server.require_patient"), patch("server.lookup") as lookup, \
                patch("server.insert_id") as insert:
            lookup.side_effect = [{"staff_id": 501, "facility_id": 1001}, {"facility_id": 1002}]
            with self.assertRaisesRegex(server.ApiError, "does not work"):
                server.create_action(MagicMock(), PATIENT, "appointment",
                                     {"doctorId": 501, "facility": "Other Hospital"})
            insert.assert_not_called()

    def test_lab_publish_cannot_overwrite_completed_report(self):
        technician = {**ADMIN, "user_id": 8, "role": "Lab Technician", "staff_id": 506}
        with patch("server.lookup", return_value={"facility_id": 1001}), \
                patch("server.execute", return_value=0), patch("server.audit") as audit:
            with self.assertRaises(server.ApiError) as error:
                server.create_action(MagicMock(), technician, "lab-result",
                                     {"orderId": 1001, "result": "Negative", "flag": "Non-Reactive / Normal"})
            self.assertEqual(error.exception.status, 409)
            audit.assert_not_called()

    def test_facility_boundary_rejected(self):
        with self.assertRaises(server.ApiError) as error:
            server.require_facility(DOCTOR, 1002)
        self.assertEqual(error.exception.status, 403)

    def test_patient_state_contains_only_self_and_no_operational_data(self):
        sample = {key: [] for key in server.STATE_QUERIES}
        sample["patients"] = [{"id": 9001}, {"id": 9002}]
        sample["appointments"] = [{"patientId": 9001}, {"patientId": 9002}]
        sample["labOrders"] = [{"patientId": 9001}, {"patientId": 9002}]
        sample["beds"] = [{"patientId": 9002}]
        sample["auditLog"] = [{"target": "Sensitive record"}]
        with patch("server.rows", side_effect=lambda connection, query: copy.deepcopy(
                sample[next(key for key, value in server.STATE_QUERIES.items() if value == query)])):
            result = server.state(MagicMock(), PATIENT)
        self.assertEqual(result["patients"], [{"id": 9001}])
        self.assertEqual(result["appointments"], [{"patientId": 9001}])
        self.assertEqual(result["labOrders"], [{"patientId": 9001}])
        self.assertEqual(result["beds"], [])
        self.assertEqual(result["auditLog"], [])

    def test_nurse_cannot_update_a_discharged_admission(self):
        nurse = {**ADMIN, "user_id": 3, "role": "Nurse", "staff_id": 505}
        with patch("server.lookup", return_value={"patient_id": 9001, "facility_id": 1001}), \
                patch("server.require_patient"), patch("server.execute", return_value=0), \
                patch("server.audit") as audit:
            with self.assertRaises(server.ApiError) as error:
                server.create_action(MagicMock(), nurse, "care-note",
                                     {"admissionId": 1, "bp": "118/78", "temperature": "98.6", "notes": "Demo care"})
            self.assertEqual(error.exception.status, 409)
            audit.assert_not_called()

    def test_database_transaction_rolls_back_and_closes_on_failure(self):
        database = server.Database.__new__(server.Database)
        database.odbc = MagicMock()
        database.connection_string = "fake"
        connection = database.odbc.connect.return_value
        with patch("server.execute"), self.assertRaises(server.ApiError):
            with database.connect():
                raise server.ApiError("Rejected operation")
        connection.commit.assert_not_called()
        connection.rollback.assert_called_once()
        connection.close.assert_called_once()

class FakeOdbcError(Exception):
    pass


class FakeDatabase:
    odbc = type("Odbc", (), {"Error": FakeOdbcError})

    def __init__(self):
        self.connection = MagicMock()

    @contextmanager
    def connect(self):
        yield self.connection


class HttpTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.http = server.ThreadingHTTPServer(("127.0.0.1", 0), server.Handler)
        cls.port = cls.http.server_address[1]
        cls.http.database = FakeDatabase()
        cls.http.sessions = {}
        cls.http.session_lock = threading.Lock()
        cls.http.hosts = {f"127.0.0.1:{cls.port}", f"localhost:{cls.port}"}
        cls.http.origins = {f"http://{host}" for host in cls.http.hosts}
        cls.thread = threading.Thread(target=cls.http.serve_forever, daemon=True)
        cls.thread.start()

    @classmethod
    def tearDownClass(cls):
        cls.http.shutdown()
        cls.http.server_close()
        cls.thread.join()

    def request(self, method, path, body=None, headers=None):
        connection = HTTPConnection("127.0.0.1", self.port, timeout=5)
        try:
            connection.request(method, path, body=body, headers=headers or {})
            response = connection.getresponse()
            return response.status, dict(response.getheaders()), response.read()
        finally:
            connection.close()

    def test_state_requires_session(self):
        status, _, content = self.request("GET", "/api/state")
        self.assertEqual(status, 401)
        self.assertIn("session expired", json.loads(content)["error"])

    def test_cross_origin_session_request_is_denied(self):
        status, _, _ = self.request("POST", "/api/session", json.dumps({"role": "Patient"}),
                                   {"Content-Type": "application/json", "X-CareBase": "1", "Origin": "https://untrusted.invalid"})
        self.assertEqual(status, 403)

    def test_session_cookie_and_authenticated_state(self):
        headers = {"Content-Type": "application/json", "X-CareBase": "1"}
        with patch("server.rows", return_value=[PATIENT]):
            status, response_headers, _ = self.request("POST", "/api/session", '{"role":"Patient"}', headers)
            self.assertEqual(status, 200)
            cookie = response_headers["Set-Cookie"]
            self.assertIn("HttpOnly", cookie)
            self.assertIn("SameSite=Strict", cookie)
            with patch("server.state", return_value={"patients": [{"id": 9001}]}):
                status, _, content = self.request("GET", "/api/state", headers={"Cookie": cookie.split(";")[0]})
                self.assertEqual(status, 200)
                self.assertEqual(json.loads(content)["patients"], [{"id": 9001}])

    def test_schema_identifier_cannot_inject_sql(self):
        token = "test-schema-token"
        self.http.sessions[token] = (1, dt.datetime.now() + dt.timedelta(minutes=1))
        with patch("server.rows", return_value=[ADMIN]) as query:
            status, _, _ = self.request("GET", "/api/schema/PATIENT;DROP",
                                       headers={"Cookie": f"carebase_session={token}"})
            self.assertEqual(status, 404)
            # Only the safe parameterized user lookup executes.
            self.assertEqual(query.call_count, 1)


if __name__ == "__main__":
    unittest.main()
