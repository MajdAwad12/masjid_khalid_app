"use strict";

const assert = require("node:assert/strict");
const {createHash, randomUUID} = require("node:crypto");

async function testAnnouncementCovers({db, bucket, host, call, token, uid}) {
  assert.match(host, /^(localhost|127\.0\.0\.1):\d+$/);
  assert.match(bucket.name, /^demo-/);
  const bytes = Buffer.from("cover regression fixture");
  const publicOrigin = "https://firebasestorage.googleapis.com";
  const url = (path, downloadToken) => publicOrigin + "/v0/b/" + bucket.name +
    "/o/" + encodeURIComponent(path) + "?alt=media&token=" + downloadToken;
  function local(url) {
    assert.ok(url.startsWith(publicOrigin + "/v0/b/" + bucket.name + "/o/"));
    return url.replace(publicOrigin, "http://" + host);
  }
  const get = (url) => fetch(local(url));
  const save = (path, downloadToken, data = bytes) => bucket.file(path).save(data, {
    metadata: {contentType: "image/png", metadata: {firebaseStorageDownloadTokens: downloadToken}},
  });
  const ref = db.collection("announcements").doc();
  const hidden = db.collection("hidden_announcements").doc(ref.id);
  const job = db.collection("security_announcement_cover_hides").doc(ref.id);
  const receipt = db.collection("security_public_notification_deliveries").doc("announcements_" + ref.id);
  const cover = "announcements/" + ref.id + "/images/cover_1.png";
  const foreign = "announcements/" + randomUUID() + "/images/cover_1.png";
  const other = cover.replace("cover_1", "cover_2");
  const originalToken = randomUUID();
  const originalUrl = url(cover, originalToken);
  const base = {title: "Legacy fixture", description: "Keep this text", createdBy: uid, publishedAt: new Date(0)};
  const move = (hidden) => call("setAnnouncementHidden", {id: ref.id, hidden}, token);
  const cleanup = (path, auth = token) =>
    call("cleanupUnreferencedAnnouncementCover", {id: ref.id, path}, auth);
  async function denied(fields, label) {
    await ref.set({...base, ...fields});
    const before = await ref.get();
    const response = await move(true);
    assert.equal(response.body.error?.status, "FAILED_PRECONDITION", label);
    const after = await ref.get();
    assert.ok(after.updateTime.isEqual(before.updateTime), label + ": original untouched");
    assert.equal((await hidden.get()).exists, false, label);
    assert.equal((await job.get()).exists, false, label);
    console.log("PASS: hide refused " + label);
  }
  try {
    const archivedLegacy = db.collection("hidden_announcements").doc();
    await archivedLegacy.set({...base, imageUrl: "https://example.invalid/legacy.png"});
    const legacySnapshot = await archivedLegacy.get();
    const replay = await call("setAnnouncementHidden", {id: archivedLegacy.id, hidden: true}, token);
    assert.equal(replay.body.error?.status, "FAILED_PRECONDITION", "uncertified prior hide");
    assert.ok((await archivedLegacy.get()).updateTime.isEqual(legacySnapshot.updateTime));
    assert.equal((await db.collection("announcements").doc(archivedLegacy.id).get()).exists, false);
    await archivedLegacy.delete();
    console.log("PASS: an unverified prior hide cannot report success on retry");
    await save(cover, originalToken);
    await save(foreign, randomUUID());
    await save(other, randomUUID());
    const external = "https://example.invalid/cover.png";
    for (const [label, fields] of [
      ["unrecognized URL only", {imageUrl: external}],
      ["external URL with managed path", {imageUrl: external, imagePath: cover}],
      ["different owned paths", {imageUrl: originalUrl, imagePath: other}],
      ["different announcement URL", {imageUrl: url(foreign, originalToken), imagePath: cover}],
      ["different announcement path", {imageUrl: originalUrl, imagePath: foreign}],
      ["wrong bucket", {imageUrl: originalUrl.replace(bucket.name, "other.example")}],
      ["malformed encoding", {imageUrl: originalUrl.replace("%2F", "%ZZ")}],
      ["generation-specific URL", {imageUrl: originalUrl + "&generation=1"}],
      ["duplicate media parameter", {imageUrl: originalUrl + "&alt=media"}],
      ["non-string field", {imagePath: false, imageUrl: originalUrl}],
      ["nested image reference", {imagePath: cover + "/nested"}],
      ["unreferenced cover with empty fields", {}],
    ]) await denied(fields, label);
    await denied({imagePath: cover, imageUrl: originalUrl}, "additional unidentified object");
    assert.deepEqual((await bucket.file(other).download())[0], bytes);
    await bucket.file(other).delete();
    assert.deepEqual((await bucket.file(foreign).download())[0], bytes);
    assert.deepEqual(Buffer.from(await (await get(originalUrl)).arrayBuffer()), bytes);
    await bucket.file(cover).delete();
    await denied({imagePath: cover, imageUrl: originalUrl}, "missing source");
    await ref.set(base);
    assert.equal((await move(true)).status, 200, "no cover");
    assert.equal((await move(false)).status, 200);

    for (const kind of ["URL only", "path only", "interrupted after retirement"]) {
      const oldToken = randomUUID();
      const oldUrl = url(cover, oldToken);
      await save(cover, oldToken);
      const fields = kind === "path only" ? {imagePath: cover} : {imageUrl: oldUrl};
      await ref.set({...base, ...fields});
      if (kind === "interrupted after retirement") {
        // Recreate the durable checkpoint just before the final Firestore commit.
        const rotation = randomUUID();
        const next = cover.slice(0, cover.lastIndexOf("/") + 1) +
          createHash("sha256").update(rotation).digest("hex");
        const [meta] = await bucket.file(cover).getMetadata();
        await bucket.file(next).save(bytes, {metadata: {contentType: "image/png",
          metadata: {masjidCoverRotation: rotation}}});
        await bucket.file(cover).delete();
        assert.equal((await hidden.get()).exists, false);
        await job.create({rotation, path: cover, generation: String(meta.generation), md5: meta.md5Hash});
        const deadline = Date.now() + 60000;
        while (!(await hidden.get()).exists && Date.now() < deadline) {
          await new Promise((resolve) => setTimeout(resolve, 150));
        }
        assert.equal((await hidden.get()).exists, true, "worker completes without a second client request");
      }
      const results = await Promise.all([move(true), move(true)]);
      assert.ok(results.every((r) => r.status === 200), kind + " retries");
      const archived = await hidden.get();
      assert.equal(archived.get("imageUrl"), "", "hidden record carries no bearer URL");
      assert.equal(archived.get("description"), base.description);
      assert.equal(archived.get("createdBy"), uid);
      assert.equal((await ref.get()).exists, false);
      assert.equal((await job.get()).exists, false);
      assert.ok([401, 403, 404].includes((await get(oldUrl)).status));
      const next = archived.get("imagePath");
      assert.notEqual(next, cover);
      const [privateMeta] = await bucket.file(next).getMetadata();
      assert.ok(!privateMeta.metadata?.firebaseStorageDownloadTokens, "hide creates no download token");
      assert.deepEqual((await bucket.file(next).download())[0], bytes);
      assert.equal((await move(false)).status, 200);
      const restored = await ref.get();
      assert.equal(new URL(restored.get("imageUrl")).searchParams.has("token"), false);
      assert.deepEqual(Buffer.from(await (await get(restored.get("imageUrl"))).arrayBuffer()), bytes);
      assert.ok([401, 403, 404].includes((await get(oldUrl)).status));
      await bucket.file(next).delete();
      console.log("PASS: " + kind + " hide, retry, byte-preserving restore");
    }
    const cleanupDoc = db.collection("announcements").doc();
    const cleanupPath = "announcements/" + cleanupDoc.id + "/images/cover_legacy.png";
    // First show the trigger preserves an ambiguous path. A subsequent
    // URL-only deletion acts as a positive control on the same trigger.
    await save(cleanupPath, originalToken);
    await cleanupDoc.set({...base, imagePath: cleanupPath, imageUrl: external});
    await cleanupDoc.delete();
    const positive = db.collection("announcements").doc();
    const positivePath = "announcements/" + positive.id + "/images/cover_legacy.png";
    await save(positivePath, originalToken);
    await positive.set({...base, imageUrl: url(positivePath, originalToken)});
    await positive.delete();
    const deadline = Date.now() + 60000;
    while ((await bucket.file(positivePath).exists())[0] && Date.now() < deadline) {
      await new Promise((resolve) => setTimeout(resolve, 150));
    }
    assert.equal((await bucket.file(positivePath).exists())[0], false, "legacy URL-only delete trigger");
    assert.deepEqual((await bucket.file(cleanupPath).download())[0], bytes, "ambiguous image preserved");
    await bucket.file(cleanupPath).delete();
    console.log("PASS: cleanup preserves ambiguous images and removes a verified URL-only cover");
    // Pause background delivery only while constructing interrupted jobs.
    // The real callable uses the same durable job and Storage preconditions.
    const hub = process.env.FIREBASE_EMULATOR_HUB;
    assert.match(hub, /^(127\.0\.0\.1|localhost):\d+$/);
    async function background(command) {
      const r = await fetch("http://" + hub + "/functions/" + command + "BackgroundTriggers", {method: "PUT"});
      assert.equal(r.status, 200);
    }
    await background("disable");
    try {
      // A real verified administrator with a stale editor tries to clean up
      // at deterministic checkpoints while the background worker is paused.
      await save(cover, originalToken);
      const [source] = await bucket.file(cover).getMetadata();
      const rotation = randomUUID();
      const replacement = "announcements/" + ref.id + "/images/" +
        createHash("sha256").update(rotation).digest("hex");
      await ref.set({...base, imageUrl: originalUrl}); // Legacy URL-only cover.
      assert.equal((await cleanup(cover)).status, 200);
      assert.deepEqual((await bucket.file(cover).download())[0], bytes);
      await job.create({rotation, path: cover, generation: String(source.generation), md5: source.md5Hash});
      await bucket.file(replacement).save(bytes, {metadata: {contentType: "image/png",
        metadata: {masjidCoverRotation: rotation}}});
      async function protectedFromCleanup(path) {
        const endpoint = local(url(path, originalToken)).split("?")[0];
        const stale = await fetch(endpoint, {method: "DELETE", headers: {Authorization: "Bearer " + token}});
        assert.equal(stale.status, 403, "direct client delete denied for " + path);
        assert.equal((await cleanup(path)).status, 200, "safe cleanup request completes");
        assert.deepEqual((await bucket.file(path).download())[0], bytes, "protected object survives");
      }
      await protectedFromCleanup(cover);
      await protectedFromCleanup(replacement);
      await bucket.file(cover).delete(); // Worker has retired the old URL.
      await protectedFromCleanup(replacement);
      assert.equal((await move(true)).status, 200, "resume hide");
      assert.equal((await hidden.get()).get("imagePath"), replacement);
      await protectedFromCleanup(replacement);
      assert.equal((await move(false)).status, 200);
      assert.deepEqual(Buffer.from(await (await get((await ref.get()).get("imageUrl"))).arrayBuffer()), bytes);
      assert.ok([401, 403, 404].includes((await get(originalUrl)).status));
      assert.equal((await cleanup(replacement)).status, 200);
      assert.deepEqual((await bucket.file(replacement).download())[0], bytes);
      await ref.update({imageUrl: "", imagePath: ""});
      assert.equal((await cleanup(replacement, null)).status, 401);
      assert.equal((await cleanup(foreign)).body.error?.status, "INVALID_ARGUMENT");
      assert.deepEqual((await bucket.file(foreign).download())[0], bytes);
      assert.equal((await cleanup(replacement)).status, 200, "editor removes detached cover");
      assert.equal((await bucket.file(replacement).exists())[0], false);
      assert.equal((await cleanup(replacement)).status, 200, "retry is idempotent");
      console.log("PASS: stale client and editor cleanup cannot delete a rotating, hidden or restored cover; detached cleanup succeeds");

      await ref.set(base);
      await job.create({state: "incomplete"});
      assert.equal((await move(true)).body.error?.status, "FAILED_PRECONDITION");
      assert.equal((await hidden.get()).exists, false, "malformed job cannot complete a hide");
      await job.delete();
      for (const fault of ["missing backup and source", "changed generation", "unrelated destination"]) {
        await save(cover, originalToken);
        const [source] = await bucket.file(cover).getMetadata();
        const rotation = randomUUID();
        const target = cover.slice(0, cover.lastIndexOf("/") + 1) +
          createHash("sha256").update(rotation).digest("hex");
        const checkpoint = {rotation, path: cover, generation: String(source.generation), md5: source.md5Hash};
        await ref.set({...base, imagePath: cover, imageUrl: originalUrl});
        if (fault === "missing backup and source") await bucket.file(cover).delete();
        if (fault === "changed generation") checkpoint.generation = "1";
        if (fault === "unrelated destination") await save(target, randomUUID(), Buffer.from("other content"));
        await job.create(checkpoint);
        if (fault === "unrelated destination") {
          const publicTarget = local(url(target, originalToken)).split("&token=")[0];
          assert.equal((await fetch(publicTarget)).status, 403, "replacement stays private during rotation");
          const patch = await fetch(local(originalUrl).split("?")[0], {method: "PATCH",
            headers: {Authorization: "Bearer " + token, "Content-Type": "application/json"},
            body: JSON.stringify({contentType: "image/png"})});
          assert.equal(patch.status, 403, "pending cover cannot be overwritten by a client");
        }
        const failure = await move(true);
        assert.equal(failure.body.error?.status, "FAILED_PRECONDITION", fault);
        assert.equal((await hidden.get()).exists, false);
        assert.equal((await ref.get()).get("imageUrl"), originalUrl);
        if (fault !== "missing backup and source") {
          assert.deepEqual((await bucket.file(cover).download())[0], bytes);
        }
        if (fault === "unrelated destination") {
          assert.deepEqual((await bucket.file(target).download())[0], Buffer.from("other content"));
          await bucket.file(target).delete(); // Remove the test fixture only.
          assert.equal((await move(true)).status, 200, "retry after fixture repair");
          assert.equal((await move(false)).status, 200);
          await bucket.file((await ref.get()).get("imagePath")).delete();
        } else {
          assert.equal((await job.get()).exists, false, "unmodified public record unlocked");
        }
        console.log("PASS: interrupted hide preserves data for " + fault);
      }
    } finally {
      await background("enable");
    }

  } finally {
    await Promise.all([ref.delete(), hidden.delete(), job.delete(), receipt.delete()]);
    await bucket.file(foreign).delete({ignoreNotFound: true});
  }
}

module.exports = {testAnnouncementCovers};
