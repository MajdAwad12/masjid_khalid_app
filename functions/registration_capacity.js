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
function nameId(program, roster, fullName) {
  const name = canonicalName(fullName);
  if (!name) throw new HttpsError("invalid-argument", "Name is empty.");
  return createHash("sha256").update(JSON.stringify([
    roster.id, program.id, name,
  ])).digest("hex");
}

function blockedNameRef(program, roster, fullName) {
  const kind = roster.id === "course_registrations" ? "course" : "activity";
  return countsRef(program.ref.firestore, kind, program.id)
      .collection("blockedNames").doc(nameId(program, roster, fullName));
}

async function registrationForName(tx, program, roster, parentField, fullName) {
  const id = nameId(program, roster, fullName);
  const ref = roster.doc(id);
  const [direct, removed] = await tx.getAll(ref,
      blockedNameRef(program, roster, fullName));
  if (direct.exists || removed.exists) return {ref, exists: true};
  if (program.get("registrationNameVersion") !== 1) {
    const legacy = await tx.get(roster.where(parentField, "==", program.id)
        .select("fullName"));
    const exists = legacy.docs.some((row) => {
      const stored = row.get("fullName");
      return typeof stored === "string" &&
        canonicalName(stored) === canonicalName(fullName);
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

function publishFull(tx, program, counts, capacity = program.get("capacity")) {
  const isFull = capacity > 0 &&
    counts.pendingCount + counts.acceptedCount >= capacity;
  const fields = {};
  if (program.get("isFull") !== isFull) fields.isFull = isFull;
  for (const state of states) {
    const key = state + "Count";
    if (program.get(key) !== undefined) fields[key] = FieldValue.delete();
  }
  if (Object.keys(fields).length) tx.update(program.ref, fields);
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
      if (publicSubmission) {
        publishFull(tx, program, counts);
        return false;
      }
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
  publishFull(tx, program, counts);
  tx.set(ref, counts);
  return counts;
}

async function checkCapacityChange(tx, program, capacity) {
  const old = program.get("capacity");
  if (old === capacity && typeof program.get("isFull") === "boolean") return;
  const kind = program.ref.parent.id === "courses" ? "course" : "activity";
  const roster = program.ref.firestore.collection(kind + "_registrations")
      .where(kind + "Id", "==", program.id);
  const counts = await rosterCounts(tx, roster);
  if (capacity > 0 && capacity < counts.pendingCount + counts.acceptedCount) {
    throw new HttpsError("failed-precondition",
        "Capacity below occupied seats.");
  }
  publishFull(tx, program, counts, capacity);
  tx.set(countsRef(program.ref.firestore, kind, program.id), counts);
}

function initialRegistration(status) {
  const automatic = status === "accepted";
  return {status,
    decidedBy: automatic ? "automatic" : null,
    decidedAt: automatic ? FieldValue.serverTimestamp() : null,
    notificationState: automatic ? "ready" : "not-sent",
    ...(automatic ? {notifyAutomatic: true} : {})};
}

module.exports = {rosterCounts, blockedNameRef, publishFull,
  registrationForName,
  countsRef, changeSeats,
  initialRegistration, installationAllowance, checkCapacityChange};
