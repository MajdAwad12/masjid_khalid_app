'use strict';

const {createRequire} = require('node:module');
const path = require('node:path');
const requireFunctions = createRequire(path.resolve(__dirname, '../functions/package.json'));
const {countsRef, rosterCounts} = requireFunctions('./registration_capacity');

async function recountClosedProgram(db, kind, id) {
  if (!['course', 'activity'].includes(kind) || !/^[a-zA-Z0-9]{10,40}$/.test(id)) {
    throw new Error('Expected course or activity and the exact program document ID.');
  }
  const parent = db.collection(kind === 'course' ? 'courses' : 'activities').doc(id);
  const counter = countsRef(db, kind, id);
  const roster = db.collection(kind + '_registrations').where(kind + 'Id', '==', id);
  return db.runTransaction(async tx => {
    const [program] = await tx.getAll(parent, counter);
    if (!program.exists || program.get('isOpen') !== false) {
      throw new Error('The selected program must exist and registration must be closed.');
    }
    const totals = await rosterCounts(tx, roster);
    tx.set(counter, totals);
    return totals;
  });
}

if (require.main === module) {
  (async () => {
    const [projectId, kind, id] = process.argv.slice(2);
    if (projectId !== 'masjid-khalid-app') throw new Error('Specify masjid-khalid-app explicitly.');
    if (process.env.FIRESTORE_EMULATOR_HOST) throw new Error('Unset FIRESTORE_EMULATOR_HOST for production.');
    const {initializeApp} = requireFunctions('firebase-admin/app');
    const {getFirestore} = requireFunctions('firebase-admin/firestore');
    const db = getFirestore(initializeApp({projectId}));
    console.log(projectId, kind, id, await recountClosedProgram(db, kind, id));
  })().catch(error => { console.error(error.message); process.exitCode = 1; });
}

module.exports = {recountClosedProgram};
