"use strict";
/* eslint-disable require-jsdoc */
const {HttpsError} = require("firebase-functions/v2/https");
const {FieldValue} = require("firebase-admin/firestore");

const {createHash} = require("node:crypto");

function canonicalName(value) {
  return value.normalize("NFKC").replace(/[\p{Cf}\u0640]/gu, "")
      .trim().replace(/\s+/gu, " ").toLowerCase();
}

// Every writer reads the same name-derived document inside its transaction.
// Older programs can also have phone-derived or random registration IDs.
async function registrationForName(tx, program, roster, parentField, fullName) {
  const name = canonicalName(fullName);
  if (!name) throw new HttpsError("invalid-argument", "Name is empty.");
  const id = createHash("sha256").update(JSON.stringify([
    roster.id, program.id, name,
  ])).digest("hex");
  const ref = roster.doc(id);
  const direct = await tx.get(ref);
  if (direct.exists) return {ref, exists: true};
  if (program.get("registrationNameVersion") !== 1) {
    const legacy = await tx.get(roster.where(parentField, "==", program.id)
        .select("fullName"));
    const exists = legacy.docs.some((row) => {
      const stored = row.get("fullName");
      return typeof stored === "string" && canonicalName(stored) === name;
    });
    return {ref, exists};
  }
  return {ref, exists: false};
}

const installationAllowance = {course: 8, activity: 10};
const states = ["pending", "accepted", "rejected"];
const occupiesSeat = (status) => status === "pending" || status === "accepted";

function countsRef(db, kind, id) {
  return db.collection(kind + "_counts").doc(id);
}

async function rosterCounts(tx, roster) {
  const entries = await Promise.all(states.map(async (state) => {
    const rows = roster.where("status", "==", state);
    const [all, removed] = await Promise.all([
      tx.get(rows.count()), tx.get(rows.where("removed", "==", true).count()),
    ]);
    return [state + "Count", all.data().count - removed.data().count];
  }));
  return Object.fromEntries(entries);
}

// Every seat mutation locks the same private document, including the first
// reservation on older programs whose public counters may have drifted.
async function changeSeats(tx, program, from, to, options = {}) {
  const {device, publicSubmission, recount} = options;
  const db = program.ref.firestore;
  const kind = program.ref.parent.id === "courses" ? "course" : "activity";
  const ref = countsRef(db, kind, program.id);
  const roster = db.collection(kind + "_registrations")
      .where(kind + "Id", "==", program.id);
  const stored = await tx.get(ref);
  let counts = stored.data();
  const valid = counts && states.every((state) => {
    const n = counts[state + "Count"];
    return Number.isSafeInteger(n) && n >= 0;
  });
  if (recount || !valid || (states.includes(from) && !counts[from + "Count"])) {
    counts = await rosterCounts(tx, roster);
  }
  if (!occupiesSeat(from) && occupiesSeat(to)) {
    const capacity = program.get("capacity");
    const occupied = counts.pendingCount + counts.acceptedCount;
    if (capacity > 0 && occupied >= capacity) {
      if (publicSubmission) return false;
      throw new HttpsError("resource-exhausted", "No available seats.");
    }
    if (device) {
      const matches = await tx.get(roster.where("deviceKeyHash", "==", device)
          .select("status", "removed"));
      const held = matches.docs.filter((doc) =>
        doc.get("removed") !== true && occupiesSeat(doc.get("status")),
      ).length;
      if (held >= installationAllowance[kind]) {
        if (publicSubmission) return false;
        throw new HttpsError("resource-exhausted", "Installation seat limit.");
      }
    }
  }
  if (states.includes(from)) counts[from + "Count"]--;
  if (states.includes(to)) counts[to + "Count"]++;
  // Older clients disable enrollment using the historical parent fields.
  // Retire these on staff writes only. Public submissions never change the
  // public document, even the first time a private counter is initialized.
  if (!publicSubmission && states.some((state) =>
    program.get(state + "Count") !== undefined)) {
    tx.update(program.ref, {acceptedCount: FieldValue.delete(),
      pendingCount: FieldValue.delete(), rejectedCount: FieldValue.delete()});
  }
  tx.set(ref, counts);
  return counts;
}

async function checkCapacityChange(tx, program, capacity) {
  const old = program.get("capacity");
  if (capacity == null || (old > 0 && capacity >= old)) return;
  const kind = program.ref.parent.id === "courses" ? "course" : "activity";
  const roster = program.ref.firestore.collection(kind + "_registrations")
      .where(kind + "Id", "==", program.id);
  const counts = await rosterCounts(tx, roster);
  if (capacity < counts.pendingCount + counts.acceptedCount) {
    throw new HttpsError("failed-precondition",
        "Capacity below occupied seats.");
  }
}

function initialRegistration(status) {
  const automatic = status === "accepted";
  return {status,
    decidedBy: automatic ? "automatic" : null,
    decidedAt: automatic ? FieldValue.serverTimestamp() : null,
    notificationState: automatic ? "ready" : "not-sent",
    ...(automatic ? {notifyAutomatic: true} : {})};
}

module.exports = {rosterCounts, registrationForName, countsRef, changeSeats,
  initialRegistration, installationAllowance, checkCapacityChange};
