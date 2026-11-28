"use strict";

/* eslint-disable require-jsdoc */
async function cleanupDeletedProgram(db, bucket, kind, id) {
  const parents = kind === "course" ? "courses" : "activities";
  const roster = db.collection(kind + "_registrations")
      .where(kind + "Id", "==", id);
  let removed = 0;
  for (;;) {
    const page = await roster.limit(32).get();
    if (page.empty) break;
    // Keep the indexed row until its descendants are gone so a retry
    // can still discover it after a partial failure.
    await Promise.all(page.docs.map(async ({ref}) => {
      for (const child of await ref.listCollections()) {
        await db.recursiveDelete(child);
      }
      await ref.delete();
    }));
    removed += page.size;
  }
  for (const ref of [
    db.collection(parents).doc(id),
    db.collection(kind + "_counts").doc(id),
    db.collection("security_public_notification_deliveries")
        .doc(parents + "_" + id),
  ]) {
    await db.recursiveDelete(ref);
  }
  // The parent ID is validated by the caller. Never follow a stored URL
  // or imagePath to another program, collection or bucket.
  await bucket.deleteFiles({
    prefix: parents + "/" + id + "/images/", versions: true,
  });
  return removed;
}

module.exports = {cleanupDeletedProgram};
