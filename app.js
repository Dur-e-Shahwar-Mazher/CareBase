"use strict";

let busy = false;
let selectedBillingPatientId = null;
const ACTION_ROLES = {
  openAdmitModal: ["System Admin", "Doctor", "Nurse", "Clerk / Reception"],
  dischargeBed: ["System Admin", "Doctor", "Nurse", "Clerk / Reception"],
  openPatientModal: ["System Admin", "Doctor", "Clerk / Reception"],
  openStaffModal: ["System Admin"],
  openConsultationModal: ["Doctor"],
  openTransferModal: ["System Admin", "Doctor", "Paramedic / EMS"],
  openBloodModal: ["System Admin", "Doctor", "Nurse", "Paramedic / EMS"],
  quickIssueBlood: ["System Admin", "Doctor", "Nurse", "Paramedic / EMS"],
  openLabEntryModal: ["Lab Technician"],
  openAppointmentModal: ["Patient", "System Admin", "Clerk / Reception"],
  openTraineeLogModal: ["Medical Trainee"],
  openTraineeCaseModal: ["Medical Trainee"]
};

async function api(path, body) {
  const options = { credentials: "same-origin", cache: "no-store" };
  if (body !== undefined) {
    options.method = "POST";
    options.headers = { "Content-Type": "application/json", "X-CareBase": "1" };
    options.body = JSON.stringify(body);
  }
  const response = await fetch(path, options);
  const type = response.headers.get("Content-Type") || "";
  if (!type.includes("application/json")) {
    throw new Error(`Unexpected server response (${response.status}). Check the backend terminal.`);
  }
  const result = await response.json();
  if (!response.ok) throw new Error(result.error || `Request failed (${response.status}).`);
  return result;
}

async function loadState() {
  db = await api("/api/state");
  const user = db.currentUser;
  currentRole = user.role;
  ROLES[currentRole].user = user.display_name;
  const facility = db.facilities.find(f => f.id === user.facility_id);
  ROLES[currentRole].facility = facility
    ? `${facility.name} / ${currentRole}`
    : currentRole === "Patient" ? "Patient Self-Service Portal" : "District Health Office";
  if (currentRole === "Doctor") activeDoctorName = user.display_name;
}

function render() {
  if (!db.currentUser) return;
  renderBase();
  document.querySelectorAll("#content button[onclick]").forEach(button => {
    const handler = button.getAttribute("onclick").match(/^([A-Za-z]+)/)?.[1];
    if (ACTION_ROLES[handler] && !ACTION_ROLES[handler].includes(currentRole)) button.hidden = true;
    if (handler === "quickIssueBlood" && currentRole !== "System Admin") {
      const index = Number(button.getAttribute("onclick").match(/\((\d+)\)/)?.[1]);
      if (db.bloodBank[index]?.facilityId !== db.currentUser.facility_id) button.hidden = true;
    }
  });
  if (currentRole === "Doctor" && currentPage === "Lab Orders & Rx") {
    const head = document.querySelector("#content .page-head");
    head.insertAdjacentHTML("beforeend", '<div class="toolbar"><button class="btn teal" onclick="openOrderModal()">+ Order Lab Test</button><button class="btn" onclick="openPrescriptionModal()">+ Prescribe Medication</button></div>');
  }
  if (["System Admin", "Paramedic / EMS"].includes(currentRole)) {
    const transfers = $("xferTable");
    if (transfers) {
      transfers.tHead.rows[0].insertAdjacentHTML("beforeend", "<th>Action</th>");
      [...transfers.tBodies[0].rows].forEach((row, index) => {
        const transfer = db.transfers[index];
        const editable = currentRole === "System Admin" || transfer.fromFacilityId === db.currentUser.facility_id;
        row.insertAdjacentHTML("beforeend", `<td>${transfer.status === "In Transit" && editable ? `<button class="btn teal sm" onclick="completeTransfer(${transfer.numericId})">Complete</button>` : ""}</td>`);
      });
    }
  }
  if (currentRole === "Patient" && currentPage === "My Health Summary") {
    // The summary must not present past appointments as upcoming.
    const table = document.querySelector("#content table");
    const appointments = db.appointments.filter(a => a.patientId === db.currentUser.patient_id);
    [...table.tBodies[0].rows].forEach((row, index) => {
      const appointment = appointments[index];
      const when = parseAppointment(appointment.date, appointment.slot);
      if (when <= new Date() || !["Scheduled", "Confirmed"].includes(appointment.status)) row.remove();
    });
  }
}

function parseAppointment(date, slot) {
  const match = slot.match(/^(\d{1,2}):(\d{2}) (AM|PM)$/);
  if (!match) throw new Error("Invalid stored appointment slot.");
  const hour = Number(match[1]) % 12 + (match[3] === "PM" ? 12 : 0);
  return new Date(`${date}T${String(hour).padStart(2, "0")}:${match[2]}:00`);
}

async function refreshFromServer() {
  if (busy) return;
  busy = true;
  try {
    await loadState();
    render();
  } catch (error) {
    showToast(`Refresh failed: ${error.message}`, true);
  } finally {
    busy = false;
  }
}

async function switchRole(roleName, doctorId) {
  if (busy) {
    showToast("Please wait for the current request to finish.", true);
    return;
  }
  busy = true;
  try {
    await api("/api/session", { role: roleName, ...(doctorId ? { doctorId } : {}) });
    await loadState();
    currentPage = ROLES[currentRole].nav[0];
    closeModal();
    render();
  } catch (error) {
    if (db.currentUser) render();
    showToast(`Portal switch failed: ${error.message}`, true);
  } finally {
    busy = false;
  }
}

function switchDoctor(doctorId) {
  return switchRole("Doctor", Number(doctorId));
}

async function save(action, body, event) {
  if (event) event.preventDefault();
  if (busy) {
    showToast("Please wait for the current request to finish.", true);
    return;
  }
  busy = true;
  const button = event?.target.querySelector('button[type="submit"]');
  if (button) button.disabled = true;
  let committed = false;
  try {
    await api(`/api/actions/${action}`, body);
    committed = true;
    closeModal();
    await loadState();
    render();
    showToast("Saved to SQL Server.");
  } catch (error) {
    showToast(`${committed ? "Saved, but refresh failed" : "Save failed"}: ${error.message}`, true);
  } finally {
    busy = false;
    if (button) button.disabled = false;
  }
}

function submitAdmission(e) {
  return save("admit", { patientId: Number($("fPat").value), bedId: Number($("fBed").value) }, e);
}

function dischargeBed(bedId) {
  return save("discharge", { bedId });
}

function submitNewPatient(e) {
  return save("patient", {
    name: $("pName").value, cnic: $("pCnic").value, age: Number($("pAge").value),
    gender: $("pGender").value, phone: $("pPhone").value, bloodGroup: $("pBlood").value,
    district: $("pDist").value, allergies: $("pAllergy").value.trim() || "None"
  }, e);
}

function submitNewStaff(e) {
  return save("staff", {
    name: $("sName").value, role: $("sRole").value, specialty: $("sSpec").value,
    facility: $("sFac").value, license: $("sLic").value
  }, e);
}

function submitConsultation(e) {
  return save("consultation", {
    patientId: Number($("cPat").value), icd11: $("cIcd").value, bp: $("cBp").value,
    temperature: $("cTemp").value, severity: $("cSev").value, notes: $("cNotes").value
  }, e);
}

function renderConsultationsView(el) {
  if (currentRole !== "Nurse") return renderConsultationsBase(el);
  el.innerHTML = `<div class="page-head"><div><h1>Vitals & Care Notes</h1>
    <p class="sub">Latest nursing observation per active admission. This does not replace a doctor's diagnosis.</p></div>
    <button class="btn teal" onclick="openCareModal()">+ Record Vitals & Care Note</button></div>
    <div class="panel"><div class="table-wrap"><table><thead><tr><th>Bed</th><th>Patient</th><th>BP</th>
    <th>Temperature (F)</th><th>Care Notes</th><th>Nurse</th><th>Recorded At</th></tr></thead><tbody>
    ${db.careNotes.map(n => `<tr><td>${esc(n.bedNo)}</td><td>${esc(n.patient)}</td><td>${esc(n.bp)}</td>
      <td>${esc(n.temperature ?? "Not recorded")}</td><td>${esc(n.notes)}</td><td>${esc(n.nurse)}</td>
      <td>${esc(n.recordedAt ?? "Not recorded")}</td></tr>`).join("")}</tbody></table></div></div>`;
}

function openCareModal() {
  modalForm("Record Latest Nursing Observation",
    selectField("Active admission", "nAdmission", db.careNotes, n => n.id, n => `${n.bedNo} / ${n.patient}`) +
    inputField("Blood pressure", "nBp", "text", 'value="118/78" maxlength="10"') +
    inputField("Temperature (F)", "nTemp", "number", 'min="80" max="115" step="0.1" value="98.6"') +
    inputField("Care notes", "nNotes", "text", 'maxlength="2000"'), "submitCare(event)");
}

function submitCare(e) {
  return save("care-note", {
    admissionId: Number($("nAdmission").value), bp: $("nBp").value,
    temperature: $("nTemp").value, notes: $("nNotes").value
  }, e);
}

function quickIssueBlood(idx) {
  const stock = db.bloodBank[idx];
  if (!stock) return showToast("Stock record is unavailable. Refresh the page.", true);
  return save("blood", { stockId: stock.numericId, units: 2 });
}

function modalForm(title, fields, submit) {
  $("modalTitle").textContent = title;
  $("modalBody").innerHTML = `<form onsubmit="${submit}"><div class="form-grid">${fields}</div>
    <div class="dialog-foot"><button type="button" class="btn secondary" onclick="closeModal()">Cancel</button>
    <button type="submit" class="btn teal">Save to Database</button></div></form>`;
  $("modal").classList.add("open");
}

function selectField(label, id, records, value, display) {
  return `<div class="field"><label for="${id}">${esc(label)}</label><select id="${id}" required>
    ${records.map(record => `<option value="${esc(value(record))}">${esc(display(record))}</option>`).join("")}</select></div>`;
}

function inputField(label, id, type = "text", attributes = "") {
  return `<div class="field"><label for="${id}">${esc(label)}</label><input id="${id}" type="${type}" required ${attributes}></div>`;
}

function localRecords(records) {
  return records.filter(r => currentRole === "System Admin" || r.facilityId === db.currentUser.facility_id);
}

function openBloodModal() {
  const stocks = localRecords(db.bloodBank);
  modalForm("Issue Blood Units",
    selectField("Blood stock", "bStock", stocks, s => s.numericId, s => `${s.facility} / ${s.group} ${s.component} (${s.units} units)`) +
    inputField("Units", "bUnits", "number", 'min="1" max="10000" value="2" step="1"'),
    "submitBlood(event)");
}

function submitBlood(e) {
  return save("blood", { stockId: Number($("bStock").value), units: Number($("bUnits").value) }, e);
}

function openTransferModal() {
  const origins = db.facilities.filter(f => currentRole === "System Admin" || f.id === db.currentUser.facility_id);
  modalForm("Initiate Inter-Hospital Transfer",
    selectField("Patient", "tPat", db.patients, p => p.id, p => `${p.name} (${p.mrNo})`) +
    selectField("Origin Hospital", "tFrom", origins, f => f.name, f => f.name) +
    selectField("Destination Hospital", "tTo", db.facilities, f => f.name, f => f.name) +
    selectField("Ambulance (origin facility)", "tAmb", db.ambulances.filter(a => a.status === "Available"), a => a.name, a => a.name) +
    inputField("Transfer reason", "tReason", "text", 'maxlength="500"'),
    "submitTransfer(event)");
  $("tFrom").addEventListener("change", filterTransferAmbulances);
  filterTransferAmbulances();
}

function filterTransferAmbulances() {
  const facility = db.facilities.find(f => f.name === $("tFrom").value);
  const options = db.ambulances.filter(a => a.status === "Available" && a.facilityId === facility?.id);
  $("tAmb").innerHTML = options.map(a => `<option>${esc(a.name)}</option>`).join("");
}

function submitTransfer(e) {
  return save("transfer", {
    patientId: Number($("tPat").value), from: $("tFrom").value, to: $("tTo").value,
    ambulance: $("tAmb").value, reason: $("tReason").value
  }, e);
}

function completeTransfer(transferId) {
  return save("complete-transfer", { transferId });
}

function submitLabEntry(e, idx) {
  const order = db.labOrders[idx];
  if (!order) {
    e.preventDefault();
    return showToast("Order is unavailable. Refresh the page.", true);
  }
  return save("lab-result", { orderId: order.numericId, result: $("lVal").value, flag: $("lFlag").value }, e);
}

function localDate(date) {
  return `${date.getFullYear()}-${String(date.getMonth() + 1).padStart(2, "0")}-${String(date.getDate()).padStart(2, "0")}`;
}

function openAppointmentModal() {
  const facilities = db.facilities.filter(f => db.staff.some(s => s.role === "Doctor" && s.facility === f.name) &&
    (["System Admin", "Patient"].includes(currentRole) || f.id === db.currentUser.facility_id));
  const tomorrow = new Date();
  tomorrow.setDate(tomorrow.getDate() + 1);
  modalForm("Book Outpatient Appointment",
    (currentRole !== "Patient" ? selectField("Patient", "aPat", db.patients, p => p.id, p => `${p.name} (${p.mrNo})`) : "") +
    selectField("Hospital", "aFac", facilities, f => f.name, f => f.name) +
    selectField("Doctor", "aDoc", db.staff.filter(s => s.role === "Doctor"), s => s.id, s => s.name) +
    inputField("Date", "aDate", "date", `min="${localDate(new Date())}" value="${localDate(tomorrow)}"`) +
    selectField("Time slot", "aSlot", ["09:30 AM", "11:00 AM", "02:15 PM"], s => s, s => s),
    "submitAppointment(event)");
  $("aFac").addEventListener("change", filterAppointmentDoctors);
  filterAppointmentDoctors();
}

function filterAppointmentDoctors() {
  $("aDoc").innerHTML = db.staff.filter(s => s.role === "Doctor" && s.facility === $("aFac").value)
    .map(s => `<option value="${s.id}">${esc(s.name)}</option>`).join("");
}

function submitAppointment(e) {
  return save("appointment", {
    ...(currentRole !== "Patient" ? { patientId: Number($("aPat").value) } : {}),
    facility: $("aFac").value, doctorId: Number($("aDoc").value), date: $("aDate").value, slot: $("aSlot").value
  }, e);
}

function meToggleConsent() {
  const patient = db.patients.find(p => p.id === db.currentUser.patient_id);
  if (!patient) return showToast("Patient profile unavailable. Refresh the page.", true);
  return save("consent", { shared: !patient.consentShared });
}

function submitTeachingRound(e) {
  return save("teaching", {
    type: $("trType").value, department: $("trDept").value, supervisorId: Number($("trSup").value),
    durationMinutes: Math.round(parseFloat($("trDur").value) * 60), topic: $("trTopic").value
  }, e);
}

function submitTraineeCase(e) {
  return save("case", {
    patientId: Number($("clPat").value), icd11: $("clIcd").value,
    supervisorId: Number($("clSup").value), procedure: $("clProc").value
  }, e);
}

function openOrderModal() {
  const visits = localRecords(db.visits);
  modalForm("Order Diagnostic Lab Test",
    selectField("Patient visit", "oVisit", visits, v => v.id, v => `V-${v.id} / ${v.patient} / ${v.type}`) +
    selectField("Test", "oTest", db.labCatalog, t => t.code, t => `${t.code} / ${t.name}`) +
    selectField("Priority", "oPriority", ["Routine", "Urgent"], s => s, s => s), "submitOrder(event)");
}

function submitOrder(e) {
  return save("lab-order", {
    visitId: Number($("oVisit").value), testCode: $("oTest").value, priority: $("oPriority").value
  }, e);
}

function openPrescriptionModal() {
  const consultations = db.consultations.filter(c => c.doctorId === db.currentUser.staff_id);
  modalForm("Prescribe Medication (Demo Only)",
    selectField("Your consultation", "rxConsultation", consultations, c => c.numericId, c => `${c.id} / ${c.patient}`) +
    selectField("Medication", "rxMedication", db.medications, m => m.id, m => m.name) +
    inputField("Dosage instructions", "rxDosage", "text", 'maxlength="200"') +
    inputField("Duration (days)", "rxDays", "number", 'min="1" max="365" step="1" value="5"'), "submitPrescription(event)");
}

function submitPrescription(e) {
  return save("prescription", {
    consultationId: Number($("rxConsultation").value), medicationId: Number($("rxMedication").value),
    dosage: $("rxDosage").value, durationDays: Number($("rxDays").value)
  }, e);
}

function renderBillingView(el) {
  const patient = db.patients.find(p => p.id === selectedBillingPatientId) || db.patients[0];
  if (!patient) {
    el.innerHTML = '<div class="panel">No patient billing records are available for this portal.</div>';
    return;
  }
  selectedBillingPatientId = patient.id;
  const canInvoice = ["System Admin", "Clerk / Reception"].includes(currentRole);
  const invoices = db.invoices.filter(i => i.patientId === patient.id);
  el.innerHTML = `<div class="page-head"><div><h1>Sehat Card & Billing</h1>
    <p class="sub">${esc(patient.name)} / ${esc(patient.mrNo)}. Coverage comes from SQL Server policies.</p></div>
    <div class="toolbar">${canInvoice ? `<select onchange="selectedBillingPatientId=Number(this.value);render()">
      ${db.patients.map(p => `<option value="${p.id}" ${p.id === patient.id ? "selected" : ""}>${esc(p.name)} (${esc(p.mrNo)})</option>`).join("")}
      </select><button class="btn teal" onclick="openInvoiceModal()">+ Create Invoice</button>` : ""}</div></div>
    <div class="cards"><div class="card"><div class="card-label">Coverage Card</div><div class="metric" style="font-size:18px">${esc(patient.sehatCard)}</div>
    <div class="card-foot">Valid until: ${esc(patient.validUntil || "No active policy")}</div></div>
    <div class="card"><div class="card-label">Remaining Coverage</div><div class="metric">PKR ${patient.cardBalance.toLocaleString()}</div>
    <div class="card-foot">Policy limit: PKR ${(patient.annualLimit || 0).toLocaleString()}</div></div></div>
    <div class="panel"><h2>Stored Invoices</h2><div class="table-wrap"><table><thead><tr>
    <th>ID</th><th>Hospital</th><th>Total</th><th>Covered</th><th>Patient Payable</th><th>Status</th></tr></thead>
    <tbody>${invoices.map(i => `<tr><td class="mono">${esc(i.id)}</td><td>${esc(i.facility)}</td>
      <td>PKR ${i.total.toLocaleString()}</td><td>PKR ${i.covered.toLocaleString()}</td>
      <td>PKR ${i.payable.toLocaleString()}</td><td><span class="tag">${esc(i.status)}</span></td></tr>`).join("")}
      ${!invoices.length ? '<tr><td colspan="6">No invoices yet.</td></tr>' : ""}</tbody></table></div></div>`;
}

function openInvoiceModal() {
  const visits = localRecords(db.visits).filter(v => v.patientId === selectedBillingPatientId);
  const patient = db.patients.find(p => p.id === selectedBillingPatientId);
  modalForm("Create Hospital Invoice",
    selectField("Patient visit", "iVisit", visits, v => v.id, v => `V-${v.id} / ${v.patient} / ${v.type}`) +
    selectField("Coverage", "iPolicy", [{ id: "", name: "Self pay (no policy)" },
      ...(patient.policyId ? [{ id: patient.policyId, name: patient.sehatCard }] : [])], p => p.id, p => p.name) +
    inputField("Total billed (PKR)", "iTotal", "number", 'min="0.01" max="9999999999.99" step="0.01"') +
    inputField("Covered amount (PKR)", "iCovered", "number", 'min="0" max="9999999999.99" step="0.01" value="0"'),
    "submitInvoice(event)");
  // Empty string means an intentional self-pay option, not an invalid selection.
  $("iPolicy").required = false;
}

function submitInvoice(e) {
  return save("invoice", {
    visitId: Number($("iVisit").value), policyId: $("iPolicy").value ? Number($("iPolicy").value) : null,
    total: $("iTotal").value, covered: $("iCovered").value
  }, e);
}

function renderSchemaSamplePreview(tableName) {
  queueMicrotask(() => loadSchema(tableName));
  return '<div id="schemaPreview" aria-live="polite">Loading SQL Server metadata...</div>';
}

async function loadSchema(tableName) {
  try {
    const result = await api(`/api/schema/${encodeURIComponent(tableName)}`);
    if (currentPage !== "52-Table Schema" || selectedSchemaTable !== tableName) return;
    const columns = result.columns;
    $("schemaPreview").innerHTML = `<h2>Columns</h2><div class="table-wrap"><table><thead>
      <tr><th>Column</th><th>SQL Type</th><th>Nullable</th><th>Identity</th></tr></thead><tbody>
      ${columns.map(c => `<tr><td class="mono">${esc(c.name)}</td><td>${esc(c.type)}</td>
        <td>${c.nullable ? "Yes" : "No"}</td><td>${c.identityColumn ? "Yes" : "No"}</td></tr>`).join("")}
      </tbody></table></div><h2 style="margin-top:20px">Stored Records (up to 100)</h2>
      <div class="table-wrap"><table><thead><tr>${columns.map(c => `<th>${esc(c.name)}</th>`).join("")}</tr></thead>
      <tbody>${result.rows.map(row => `<tr>${columns.map(c => `<td>${esc(row[c.name])}</td>`).join("")}</tr>`).join("")}
      ${!result.rows.length ? `<tr><td colspan="${columns.length}">Table is empty.</td></tr>` : ""}</tbody></table></div>`;
  } catch (error) {
    if (currentPage === "52-Table Schema" && selectedSchemaTable === tableName && $("schemaPreview")) {
      $("schemaPreview").textContent = `Schema load failed: ${error.message}`;
    }
    showToast(`Schema load failed: ${error.message}`, true);
  }
}

function exportTableCSV(tableId, filename) {
  const table = $(tableId);
  if (!table) return showToast("Export table was not found.", true);
  const excluded = new Set([...table.tHead.rows[0].cells].map((cell, index) =>
    cell.innerText.trim().toLowerCase() === "action" ? index : -1).filter(index => index >= 0));
  const content = [...table.rows].filter(row => row.style.display !== "none").map(row =>
    [...row.cells].filter((cell, index) => !excluded.has(index)).map(cell => {
      let value = cell.innerText;
      if (/^[\s]*[=+\-@\t\r]/.test(value)) value = "'" + value;
      return `"${value.replaceAll('"', '""')}"`;
    }).join(",")).join("\r\n");
  const url = URL.createObjectURL(new Blob([content], { type: "text/csv;charset=utf-8" }));
  const link = document.createElement("a");
  link.href = url;
  link.download = filename;
  link.click();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
  showToast(`Exported ${filename}`);
}

async function boot() {
  $("content").innerHTML = '<div class="panel">Connecting to local SQL Server...</div>';
  await switchRole("System Admin");
  if (!db.currentUser) {
    $("content").innerHTML = '<div class="panel"><h1>Connection failed</h1><p>Check the backend terminal, SQL Server service and config.json, then reload this page. Do not open this HTML directly.</p></div>';
  }
}

window.addEventListener("focus", () => {
  if (db.currentUser && !$("modal").classList.contains("open")) refreshFromServer();
});
boot();
