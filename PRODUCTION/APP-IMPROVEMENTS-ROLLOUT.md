# Android and iOS production rollout

## Combined registration and reminder rollout for 1.0.0+4

Use the following sequence for this change. Later sections describe earlier rollouts. Run the commands only during the approved release, from a clean checkout of the reviewed commit, with the locked Functions dependencies installed and the approved local `store-config.json` available for the Hosting predeploy hook.

1. Update the 17 registration Functions. The two submit and two inbox callables retain their existing names and now require the secure inbox credential. The other targets apply the seat-count and decision-delivery changes. Installed clients predating the secure inbox need the mobile patch to submit and read registrations.

   ```sh
   firebase deploy --project masjid-khalid-app --only "functions:registerForCourse,functions:registerForActivity,functions:myCourseRegistrations,functions:myActivityRegistrations,functions:decideCourseRegistration,functions:decideActivityRegistration,functions:adminAddCourseParticipant,functions:adminAddActivityParticipant,functions:saveCourse,functions:saveActivity,functions:reconcileCourseCounts,functions:syncCourseDeviceToken,functions:syncActivityDeviceToken,functions:notifyAutomaticCourseDecision,functions:notifyAutomaticActivityDecision,functions:recoverCourseDecisionDelivery,functions:recoverActivityDecisionDelivery"
   ```

2. Deploy the six announcement and reminder Functions. `sendPublicReminder` is new. The other five coordinate notification delivery with announcement creation, visibility changes and image handling. Pause announcement publishing and visibility changes until all six targets finish updating.

   ```sh
   firebase deploy --project masjid-khalid-app --only "functions:sendPublicReminder,functions:notifyNewAnnouncement,functions:notifyHiddenAnnouncement,functions:createHiddenAnnouncement,functions:setAnnouncementHidden,functions:finishHiddenAnnouncementCover"
   ```

3. After confirming the updated registration endpoints are active, remove the two retired callables. Verify both names disappear from the Functions inventory. These commands remove endpoint deployments only.

   ```sh
   firebase functions:delete manageCourseRegistration manageActivityRegistration --region us-central1 --project masjid-khalid-app
   firebase functions:list --project masjid-khalid-app
   ```

4. Republish the legal site. The Hosting hook regenerates the pages from the same Arabic text as the app. Verify that `/privacy` and `/terms` no longer describe manual verification. This rollout requires no Firestore rules, indexes or Storage rules deployment. Fictional registration cleanup is a separate operator action covered in [the seat recount procedure](REGISTRATION-PRIVACY.md#removing-fictional-records-in-firebase-console).

   ```sh
   firebase deploy --project masjid-khalid-app --only "hosting:legal"
   ```

5. Stage iOS and Android Shorebird patches against `1.0.0+4` from this same commit. Verify guest registration and status refresh on the originating installation, and verify foreground, background and tap behavior for a visible announcement, a hidden announcement and a notification-only reminder before promotion.

## Earlier rollout checkpoints

**Production is on hold for hosted staging and signed-device verification.** The previously prepared staging package is a subset of the full release. The zero-active-user assumption removes the old-client adoption phase. Existing production data and privacy controls still need verification.

## Google Play testing and TestFlight checkpoint

The active Firestore release in `masjid-khalid-app` matches the working tree byte for byte (ruleset `719d2b41-062d-44d8-8b8f-ef4b6bd8a11e`). Anonymous production reads found two public announcements and a missing `app_settings/support` document. Settings enumeration and hidden-announcement access were denied.

The local cover fix adds `cleanupUnreferencedAnnouncementCover` in `us-central1`, bringing the full candidate to 50 Functions. Include this administrator-only callable in staging and in the named production inventory before distributing the updated editor. Keep editing paused during the Storage rules transition. Test an interrupted hide, restoration and cleanup after an edit on the real staging bucket before enabling hiding. Older editors that send direct Storage deletes can leave detached images after an edit. The updated editor requests cleanup through the callable. Announcement-document deletion still uses the existing cleanup triggers.

Local regression verification passed. The Firebase emulators denied direct administrator deletion of both cover objects during a hide. The cleanup callable preserved referenced files and removed a detached file. Restoration returned the original bytes and the old URL stayed revoked. On an Android virtual device the editor removed a hidden cover and Storage confirmed that the detached object was gone.

## Automatic content job retirement record

**Both production Functions and their Scheduler jobs were subsequently verified absent. Skip the historical pause and delete steps while they remain absent.** Earlier read-only infrastructure inspection on November 28, 2026 verified project `masjid-khalid-app` (461885045406), two active second-generation Functions, and the following enabled HTTP Scheduler jobs. The default Firestore database listed zero TTL policies. The default Storage bucket had no lifecycle rule. Recheck the inventory immediately before the change. The owner can authorize the pause independently of the store rollout. Until then, either job can still act on production records.

| Function and region | Cloud Scheduler job ID | Current action |
| --- | --- | --- |
| `deleteExpiredAnnouncements` in `us-central1` | `firebase-schedule-deleteExpiredAnnouncements-us-central1` | Every five minutes, deletes due public and hidden announcement documents. A deletion can trigger cover cleanup. |
| `autoHideActivities` in `me-west1` | `firebase-schedule-autoHideActivities-me-west1` | Every fifteen minutes, hides due activities/trips and clears their hide deadline. |

1. Obtain production approval. Use an authenticated shell with Google Cloud CLI and Firebase CLI. Confirm project number, job IDs, regions, states and HTTP targets. Each target must end in the matching Function name in the same production project. Record the current inventory and ensure recovery backups are available. Pause administrative publishing during verification.

```sh
gcloud projects describe masjid-khalid-app --format="value(projectNumber)"
firebase functions:list --project masjid-khalid-app
gcloud scheduler jobs describe firebase-schedule-deleteExpiredAnnouncements-us-central1 --location=us-central1 --project=masjid-khalid-app --format="yaml(name,state,schedule,httpTarget.uri,attemptDeadline)"
gcloud scheduler jobs describe firebase-schedule-autoHideActivities-me-west1 --location=me-west1 --project=masjid-khalid-app --format="yaml(name,state,schedule,httpTarget.uri,attemptDeadline)"
gcloud firestore fields ttls list --database="(default)" --project=masjid-khalid-app
```

2. After matching both targets, pause only those two jobs. Repeat both job descriptions above and confirm `PAUSED`. Allow in-flight requests to finish. Review Scheduler execution and Cloud Run request logs for both Functions, including failures and retries. Both inspected Functions had 60-second timeouts and both jobs had 180-second attempt deadlines. Check for completed requests and outstanding invocations before relying on the pause. A pause cannot undo a write that already ran.

```sh
gcloud scheduler jobs pause firebase-schedule-deleteExpiredAnnouncements-us-central1 --location=us-central1 --project=masjid-khalid-app
gcloud scheduler jobs pause firebase-schedule-autoHideActivities-me-west1 --location=me-west1 --project=masjid-khalid-app
```

3. Record a read-only baseline of public/hidden document IDs and update times, activity visibility, course records, registrations and affected cover generations after the drain. Confirm each item's intended audience with the owner. Earlier installed binaries can still filter items locally until replaced. The new UI shows existing *public* items that an old client filtered solely by date. Hide any such item only through an authorized, deliberate action. Previously hidden activities stay hidden. Recovering an already deleted record is a separate, owner-approved restore from backup.
4. Retire each paused schedule with its Firebase-managed Function. Run one command at a time, verify the confirmation prompt names exactly that Function and region, and stop on errors. The Firebase CLI removes the associated Scheduler job for a scheduled v2 Function. Keep the cover cleanup, hide-retry worker, private registration delivery, security limits and account erasure functions.

```sh
firebase functions:delete deleteExpiredAnnouncements --region us-central1 --project masjid-khalid-app
firebase functions:delete autoHideActivities --region me-west1 --project masjid-khalid-app
```

5. Repeat the inventory and both job descriptions. The two Functions must be absent, and each job description must return an explicit `NOT_FOUND` from the verified project. A permission error is inconclusive. If a confirmed orphan remains, keep it paused, verify the original target and absent Function, then remove only that exact orphan using the corresponding command below. Recheck absence. Avoid broad Functions deletion or scheduler cleanup.

```sh
gcloud scheduler jobs delete firebase-schedule-deleteExpiredAnnouncements-us-central1 --location=us-central1 --project=masjid-khalid-app
gcloud scheduler jobs delete firebase-schedule-autoHideActivities-me-west1 --location=me-west1 --project=masjid-khalid-app
```

6. Deploy the reviewed remaining backend under separate approval. In particular, update `saveActivity`, `registerForActivity`, `setAnnouncementHidden`, `notifyNewAnnouncement` and `notifyNewActivity` before distributing the updated clients. Keep both retired names out of every release inventory. In staging, create synthetic past-dated public, hidden, course and trip fixtures, exercise manual hide/restore/delete, verify cover revocation and check registration cutoffs. Observe for longer than the former fifteen-minute interval. In production use the read-only baseline and execution logs over the same interval, allowing for explicitly authorized edits. Stop if any unexpected deletion or visibility change appears. Roll back individual components only from a revision that also keeps the jobs retired.

Historical `expiresAt`, `hideAt` and `autoHiddenAt` values can remain in documents. Course start times and activity departure times can still close **registration**. Firestore rules keep the existing legacy timestamp validation and admin authorization. No content timestamp backfill, field purge or security-rule relaxation is needed. [Firebase scheduled Functions](https://firebase.google.com/docs/functions/schedule-functions) · [Firebase Function deletion](https://firebase.google.com/docs/functions/manage-functions#delete_functions) · [Cloud Scheduler pause](https://cloud.google.com/sdk/gcloud/reference/scheduler/jobs/pause) · [Firestore TTL policies](https://firebase.google.com/docs/firestore/ttl)

## Final production deployment sequence

The owner confirms there are no active Android or iOS users or testers. Use one reviewed Flutter revision, dependency lock and public release version for both platforms. The Android and iOS build identifiers must each be unused and valid for their store. Keep the production app identities and signing arrangements. Both release builds select the upgraded backend contract automatically.

1. **Verify the complete release on staging.** Use `masjid-khalid-staging` and its own Firebase apps, Auth, real bucket, and runtime identities. The refreshed 20-Function staging package covers visibility, login, installation enrollment and registration. It omits the public senders, private decision-delivery workers, parts of administrator management, homework and recovery. Compare the candidate Functions manifest with every feature shipped by the app. Before expanding staging, check every callable, worker and link for the staging project, including the fixed bucket names in the production activity and homework cleanup paths. Use staging bucket references, staging login keys and staging recovery links in that package. Verify its runtime identity has access only to staging resources. Obtain separate approval for the additional staging Functions and configure staging-only mail delivery for the recovery flows. Verify real-bucket cover upload, replace, delete, hide, revocation of every original URL and byte-preserving restore. Exercise registration decisions and verified lookup for both program types, secure support create/update across devices, recovery, and account deletion using disposable staging accounts.
2. **Verify signed clients and notification transport.** Build the Android candidate for the Android Studio emulator with Google Play services. Build signed iOS staging through Codemagic using its separate bundle ID and Internal TestFlight record for the two iPhones. Keep the production App Store Connect record separate. Test first launch, permission denial, opt-in/out, sign-in/out, token refresh, foreground/background and notification tap. Publish from one administrator on two installations and check that both are excluded while an opted-in guest receives one notification. Test a separate private registration decision. An emulator or mocked FCM send cannot verify delivery on physical Android hardware. Use a physical or hosted Android device for that check or record the residual hardware gap before approving release.
3. **Record the production baseline.** After approval, verify project `masjid-khalid-app` (461885045406), default database, bucket ownership, admin identities, existing indexes, rules revisions, Functions names/regions, trigger bindings and deployed recovery secret references. Keep recoverable Firestore and Storage backups and a record of the current Auth, IAM and release configuration. Rehearse restoration in isolation. Inspect existing news/cover path and URL pairs, course visibility flags, current migration marker, expiry timestamps, registration/count records and outstanding hide jobs read-only. Check aggregate counts of eligible public installations and pending deliveries without exposing tokens. If unexpected recipients or queued events exist, resolve their origin with the owner before enabling the senders. The course page calls `initializeCourseVisibility` on admin entry. If the marker is incomplete and any course lacks a boolean flag, obtain the owner's visibility decision before opening that page. Confirm the two retired content schedules remain absent from the project and the deployment manifest. A store replacement requires no bulk edits, token import or cleanup of Firebase data.
4. **Deploy the backend during a quiet publishing window.** Use the reviewed full production Functions source and an explicit production project for every operation. Keep any required indexes and wait for new indexes to be ready. Verify the Storage service agent's Firestore rule-lookup access. Release Firestore rules, then Storage rules, and verify guest public reads, private denials and authorized administrator access. Reconcile the production inventory against the candidate. Update only named required Functions. Bring up enrollment, program/roster callables, private decision delivery and account-deletion dependencies. Preserve production recovery secrets and existing administrator/account endpoints. Verify manual deletion cleanup through `cleanupDeletedAnnouncementImage` and `cleanupDeletedHiddenAnnouncementImage`, and the `finishHiddenAnnouncementCover` worker before exposing `setAnnouncementHidden`. Verify trigger delivery and the Function identity's bucket permissions. Stop on a failed dependency.
5. **Switch all public senders before distributing clients.** Update the existing triggers `notifyNewAnnouncement`, `notifyNewCourse`, `notifyNewActivity` and `notifyNewHomework` under their existing names in the same window. Their recipients come from opt-in public installations. Keep private participant tokens separate. Check healthy revisions, a single trigger per publication type, and correct event filters before resuming publication. There is no subscriber threshold, parallel topic sender or migration campaign. Limit production smoke checks to agreed read-only observations of existing data. Perform destructive and notification exercises in staging.
6. **Replace the old store submission and release the new pair.** After explicit approval, inspect the old Open Testing release status. For an in-review or ready-to-publish release, remove its changes in Publishing overview, then discard that release before adding the new AAB. Use the same Android package/upload identity and the existing production iOS bundle ID. Build both production artifacts from the verified source with production Firebase configuration, archive hashes and signing metadata, and perform read-only smoke checks on the production-targeted candidates before broad distribution. Use the new Open Testing artifact for any required Play testing. Select the updated iOS build and manual App Store release. Coordinate the public release after both stores and the backend are ready. [Google Play release states](https://support.google.com/googleplay/android-developer/answer/9859348) and [Apple manual release](https://developer.apple.com/help/app-store-connect/manage-your-apps-availability/select-an-app-store-version-release-option/)
7. **Monitor and recover.** Watch callable errors, trigger retries, cover jobs, registration decisions and aggregate notification receipts without logging contact details or tokens. If authorization, visibility or delivery regresses, pause publication and hold further store distribution. Prefer a forward fix or a reviewed rollback of the affected component. Keep restrictive access rules, retired URL protections, private collections, registration records and delivery ledgers intact. Verify compatibility with data already written before reverting a Function or client.

## Verification for the coordinated release

| Check | Result |
| --- | --- |
| Flutter analysis and full test suite | PASS. Zero analyzer issues. The default upgraded configuration and the explicit pre-upgrade diagnostic configuration each passed 43 tests and skipped one test specific to the other configuration. Coverage includes past-dated news, course/trip visibility, registration deadlines and the removal of expiry controls. |
| Local backend and packaging checks | PASS. Functions ESLint, mocked delivery across all five publication types, 14 deletion checks, local release configuration smoke checks and listing asset dimensions passed. |
| Manual visibility and Functions discovery | PASS. The full SDK manifest contains 49 endpoints. Comparing with the previous manifest found exactly the two content schedules removed, with the definitions of all remaining endpoints preserved. The refreshed staging candidate has 20 endpoints and no mail secrets. Its emulator tests passed. The earlier 21-endpoint staging approval wrapper is superseded and refuses deployment. |
| Firebase emulators | PASS for public and private announcement access, managed cover revocation and restoration, support create/update authorization, course/activity decisions and historical registrations, opt-out, admin account lifecycle and stale-claim denial. An earlier run logged a worker startup failure. An isolated rerun delivered an actual Firestore deletion event, deleted the owned object and linked registration, and preserved an unrelated registration. |
| Android device integration (previous verification) | PASS on a local Android virtual device for administrator support creation, editing and live guest updates, and for private cover preview, editing and removal. An initial virtual-device disconnect during installation was resolved by restarting the disposable emulator and rerunning both tests. |
| Hosted and signed release checks | OPEN. Complete the full staging backend, real-bucket and runtime IAM checks, mail delivery, signed clients, APNs/FCM delivery and store checks before production approval. An Android virtual device cannot establish physical handset behavior. |

### Files changed for manual visibility

| Scope | Files |
| --- | --- |
| Flutter feeds, models and editors | `lib/screens/announcements_page.dart`, `lib/models/activity_item.dart`, `lib/screens/activities_page.dart`, `lib/screens/activity_editor_dialog.dart`, `lib/services/activities_service.dart` |
| Functions | `functions/index.js`, `functions/activities.js`, `functions/announcement_visibility.js`, `functions/public_notifications.js`, `functions/registration_privacy.js` |
| Tests | `test/firebase_compatibility_test.dart`, `test/publication_ui_test.dart`, `scripts/test-firebase-local.cjs`, `scripts/test-notifications-local.cjs`, `scripts/test-registration-privacy-local.cjs` |
| Operator instructions | `README_NEWS_EXPIRATION.txt` and this rollout report |

## Historical production diagnostics and optional local checks

The historical observations below explain the local pre-upgrade diagnostic mode. Use `--dart-define=MASJID_UPGRADED_FIREBASE=false` in a non-release build to select it. The separate debug-only emulator setting controls Firebase routing.

| Area | Production evidence and pre-upgrade diagnostic behavior |
| --- | --- |
| Firebase target | Android and iOS configuration identify `masjid-khalid-app`. The running pre-fix Android debug app had a Firestore database for this project and used the SDK default host. A read-only anonymous production query ordered by `publishedAt` descending returned HTTP 200 and found an existing public document. The check requested only the document name and did not log it. |
| Announcements and support | The released Firestore rules match `7a0f6a3:firestore.rules` after line-ending normalization. They allow public announcement reads, omit `hidden_announcements`, and allow only `app_settings/home` under settings. The Android logs recorded permission denials on the private feed and support document. A combined error branch suppressed the working public stream for administrators. Pre-upgrade diagnostic builds use the original ordered news query. The support card listens to the exact support document in every build. Denied reads use the build-time contact. Upgraded builds show a separate private-feed error and retain server-confirmed public cards. Cached or locally pending news cannot populate either feed. |
| Publishing | The deployed Functions inventory includes `saveCourse`, `saveActivity` and `saveHomework` in `us-central1`. It lacks `syncPublicInstallation` and `setAnnouncementHidden`. For enrolled installations the missing sync callable blocked new announcements and visible program/homework saves before their original writes. Pre-upgrade diagnostic builds skip enrollment, retain topic subscriptions, and omit visibility and recorded-lesson creation controls. |
| Administrator counts | The released rules lack `course_counts` and `activity_counts` access. The pre-fix app logged the resulting permission denials. Pre-upgrade diagnostic builds read the original program counters for staff from server-confirmed program snapshots. Roster counts come from authorized registration records. Public screens do not show participant counts. |
| Roster and program management | Both decision, manual-add and resend endpoints are deployed. The pre-upgrade UI supports pending decisions, correction of a previous decision and applicable resend. The historical inventory lacked `deleteCourse` and `deleteActivity`. Their controls require the upgraded build. The app directs participants to the administration for status while verified in-app lookup is unavailable. All program writes still go through the original authorized endpoints. |
| Intermittent missing record | Pre-upgrade decisions send the original document IDs and decision payload. Legacy handlers reject logical removal with `invalid-argument`. They can return `Registration not found.` for a missing parent, missing row or mismatched parent. Previously a missing callable also produced the missing-record UI. The client now distinguishes these errors. Seven days of Cloud Run request status metadata showed no HTTP errors for the two decision and two manual-add services. The specific reported row was not reproduced. |

The Git commit at `caf5cef` already included some backend contracts absent from production. Its source is a compatibility fixture, not a deployment manifest. Firebase Functions inventory establishes the deployed names and regions. Neither it nor matching Firestore rules establishes byte-for-byte identity of the deployed Functions source.

## Support contact on iPhone and Android

Builds from this checkout listen to `app_settings/support` in the default Firestore database. The signed iOS workflow includes this behavior with its existing build inputs. The global backend upgrade switch is unnecessary for this feature.

The reviewed production Firestore rules must include the support permissions and validation in `match /app_settings/{settingId}`. Preserve the deployed home-card and other collection rules. Allow a public exact-document read for support, validated creates and updates only for an authenticated administrator whose token has `admin: true` and whose `users/{uid}` profile has `role: admin`. Keep collection listing and deletion denied. The only stored fields are `name` and `phone`. The administrator's first save creates the document. This change requires no document seed, new index, Cloud Function, Storage rule or store configuration field.

An updated client shows its build-time contact while access is denied. After the rules are published, reopen the app or tap **إعادة المحاولة** as an administrator. A server-confirmed read of a missing document enables **تعديل**. Open Settings on a second device to verify that both fields change after the administrator saves. Previously distributed binaries keep their original behavior until the user installs a build containing the new listener.

## Mobile behavior with the upgraded backend

- The six destinations keep their order, RTL layout, colors, and navigation indexes. Labels use 14-point type and 27-point icons. When the longest Arabic word or minimum touch target would exceed a column, destinations use additional rows in reading order. Safe-area insets remain outside the targets.
- News supports title-only publishing, editable hidden items, and silent restoration. Existing announcement documents retain their IDs and original publication timestamps. New recorded lessons are announcements with `kind: recordedLesson` and an HTTPS `recordingUrl`. Open them in the news tab. This checkout had no existing recorded-lesson publisher. Older clients can display the announcement title.
- Course and activity rosters support pending decisions and corrections between accepted and rejected. Guest status is available immediately on the registering installation. See [registration privacy and seat maintenance](REGISTRATION-PRIVACY.md).
- Settings uses the existing theme controller and login/account routes. The theme control is physically on the right and account access on the left. The support card listens to the exact public document `app_settings/support`. Missing data falls back to the build-time contact. An authorized administrator can set a name and a normalized telephone number. A stale concurrent edit fails so an earlier editor cannot overwrite a newer contact.

## Backend and compatibility

| Data or function | Behavior |
| --- | --- |
| `announcements/{id}`, `hidden_announcements/{id}` | The public collection contains publicly listed documents. Only active administrators can read the hidden collection. The visibility callable moves a document in a transaction. Public creates bind the publisher to the authenticated UID. Administrators can restore a record with a historical expiry. Both collections retain records until a manual operation. |
| Announcement covers | A private hide job pins the original generation and checksum. The announcement stays public while the worker verifies the replacement, retires the original and checks that the old path has disappeared. One transaction then moves the document and releases the job. The hidden record has an empty URL. The copied object carries a private operation marker and no download token from the hide worker. The administrator preview uses an authenticated Storage read. Restore supplies a tokenless media URL under the public-read rule. Old builds can read the restored download URL. Already downloaded content and third-party links are outside the app's control. Offline installed builds can retain earlier public snapshots until they reconnect. |
| `app_settings/support` | Fields are `name` and `phone`. Only exact-document get is public. The rules check both the Auth administrator claim and the server-owned active profile for writes and validate the complete document. Deletion is denied. There is no seed or contact migration. |
| Existing registration and count collections | A transaction locks the registration and inventory documents. New clients submit `expectedStatus`, so competing decisions cannot both succeed from the same observed status. Existing clients retain the prior decision-correction API for eligible historical records. Staff removal is terminal. Reconciliation and erasure continue using private counts. |
| `security_public_installations`, `security_public_token_owners` | The callable binds each token to one installation secret, accepts the UID only from authenticated context, and rechecks the active profile for administrator associations. A guest can subscribe without an account. Refresh, sign-in/out and app resume synchronize ownership. Opt-out removes the public mapping. Public subscriptions use a separate secret from private participant registrations. Administrator account erasure removes owned public subscriptions. |
| `security_public_enrollment_limits` | New enrollments are limited per hashed connection address. The hourly counter is reused for that address. No raw IP, contact information or token goes into the limit document. |
| `security_public_notification_deliveries/{publication}/recipients/{receipt}` | Events page through enrolled installations, recheck visibility and ownership, skip the publisher's devices, and drop invalid or stale tokens. Public alerts show the category and the exact title a publisher reviewed for lock-screen display. Unreviewed, changed, or contact-like titles receive a category alert with an invitation to open the app. Private decision alerts include the outcome and broad program category only. Known temporary FCM rejections have bounded retries. An ambiguous handoff is suppressed on replay. FCM acceptance cannot establish delivery to a physical device. |

The updated app enrolls each opted-in installation directly. Private registration notifications continue on the existing verified delivery path. Course visibility initialization is an existing data-dependent operation covered by the preflight above.

### Notification content rollout

For the notification copy change, update these Functions together on `masjid-khalid-app`. The decision callables, token sync and recovery triggers share a sender, and each deployed function carries its own copy.

| Path | Firebase Functions |
| --- | --- |
| Public publication and publisher title review | `notifyNewAnnouncement`, `notifyNewCourse`, `notifyNewActivity`, `notifyNewHomework`, `saveCourse`, `saveActivity`, `saveHomework` |
| Course decisions and recovery | `decideCourseRegistration`, `notifyAutomaticCourseDecision`, `recoverCourseDecisionDelivery`, `syncCourseDeviceToken` |
| Activity and trip decisions and recovery | `decideActivityRegistration`, `notifyAutomaticActivityDecision`, `recoverActivityDecisionDelivery`, `syncActivityDeviceToken` |

#### Firebase production

Run from a clean checkout of the reviewed commit with the approved `store-config.json` in the project root and the locked Functions dependencies installed (`npm ci --prefix functions`). The Hosting predeploy hook generates the four legal pages for `masjid-khalid-legal`. The revised notice comes from the same Dart text displayed offline in Settings.

```sh
firebase deploy --project masjid-khalid-app --only "hosting:legal"
firebase deploy --project masjid-khalid-app --only "functions:notifyNewAnnouncement,functions:notifyNewCourse,functions:notifyNewActivity,functions:notifyNewHomework,functions:saveCourse,functions:saveActivity,functions:saveHomework,functions:decideCourseRegistration,functions:notifyAutomaticCourseDecision,functions:recoverCourseDecisionDelivery,functions:syncCourseDeviceToken,functions:decideActivityRegistration,functions:notifyAutomaticActivityDecision,functions:recoverActivityDecisionDelivery,functions:syncActivityDeviceToken"
```

Check the notice at [the public privacy page](https://masjid-khalid-legal.web.app/privacy). Existing apps receive the server copy. Publishing a reviewed public title requires the updated editor. Android uses the patched handler to show the decision body in the foreground.

#### Stage both 1.0.0+4 patches

1. **iOS** — In Codemagic, select the reviewed `main` commit and manually run `ios-shorebird-notification-patch`. This uses the existing Apple signing integration, original store defines, Xcode 26.6 and Shorebird 1.6.149. It runs the following command on macOS after preparing the signing profile and store config.

   ```sh
   shorebird patch ios --release-version=1.0.0+4 --build-name=1.0.0 --build-number=4 --track=staging --dart-define-from-file=store-config.json --export-options-plist="$HOME/export_options.plist"
   ```

   The workflow sets the disposable iOS checkout's manifest to the target before restoring packages. It checks the generated Xcode version settings, the release's Flutter revision, Xcode build `17F113`, iPhoneOS SDK build `23F81a`, and the release commit's iOS tree and package lock. Shorebird checks compiled native compatibility during staging. The original archive contains no native dependency lockfiles. On a further native failure, compare the retained `Runner.const.txt` with `xcrun otool -arch arm64 -s __TEXT __const` on the original archive's Runner. The build 3 failure changed the Xcode-generated Runner version string and numeric version constant.

2. **Android** — On the original Android release machine, use the reviewed commit, original upload signing configuration and the same `store-config.json` as the Play AAB. In PowerShell run the installed release CLI.

   ```powershell
   & C:/development/shorebird/bin/shorebird.bat patch android --release-version=1.0.0+4 --track=staging --dart-define-from-file=store-config.json
   ```

   Explicitly targeting `1.0.0+4` supplies the base version and Flutter revision to both patch builds. If Shorebird reports a native, asset or build-define mismatch, stop and reconcile the inputs with the original release. Keep the stored release assets' byte representation when checking out on Windows.

3. **Verify on devices** — Check both staging patch numbers in the Shorebird console. On a spare Android test device, run `shorebird preview --platform android --release-version=1.0.0+4 --track=staging`. On macOS the corresponding command uses `--platform ios` and requires an archive signed for the test device. An App Store distribution profile prevents sideloading this archive. The installed TestFlight and Play copies use the default stable track. If the iOS archive has App Store signing and the iOS base is still TestFlight-only, promote the iOS patch to stable after checking its platform and scope, then test it on TestFlight before public distribution. See [Shorebird's iOS preview signing guide](https://docs.shorebird.dev/code-push/preview/#ios-signing).

   On each patched device, allow the patch to download, close and reopen the app, and check the updated Arabic privacy notice offline. With notifications enabled, check a reviewed public title and both decisions for a test registration, including while the app is open, in the background and terminated. Confirm one alert per event and no private details.

4. In the Shorebird console for `1.0.0+4`, change the verified staging patch or patches to `stable`. Confirm that both platform entries are present. Promotion reuses the tested artifacts. Devices need the installed `+4` base and a subsequent app launch after patch download. For Play, the account owner must first make the already-uploaded AAB available on the intended testing or production track for users to install it.

The sender uses an application-defined 90-day freshness window. Firebase recommends tracking token refresh time and removing invalid tokens. [Firebase registration-token guidance](https://firebase.google.com/docs/cloud-messaging/manage-tokens)

## Local verification

Run Flutter checks with the repository SDK and local dependencies. The UI suite covers widths of 320, 390 and 800 logical pixels, text scales of 1.0, 1.5 and 2.0, six tappable labels, participant actions, Settings controls and announcement forms. The notification script uses an in-memory FCM transport with multiple installations. The emulator suites use disposable data and include concurrent participant decisions, erasure, stale claims, support-contact rules, cover protection and silent restoration.

```powershell
flutter analyze
flutter test
flutter test --dart-define=MASJID_UPGRADED_FIREBASE=false
npm --prefix functions run lint
node .\scripts\test-notifications-local.cjs
node .\scripts\test-deletion-local.cjs
firebase emulators:exec --project demo-masjid-rules --only "auth,firestore" "node scripts/test-public-content-rules-local.cjs"
firebase emulators:exec --project demo-masjid-local --only "auth,firestore,storage,functions" "node scripts/test-firebase-local.cjs && node scripts/test-stale-admin-token.cjs"
```

For the Functions emulator, supply dummy values for `GMAIL_SENDER_EMAIL` and `GMAIL_APP_PASSWORD` in an isolated emulator source directory's `.secret.local`. The local verification used a temporary copy of the source, a demo project and isolated CLI configuration. Use a disposable local environment for the emulator suite. The suite does not require production credentials.

The additional compatibility script `scripts/test-legacy-backend-local.cjs` requires the demo project `demo-masjid-legacy` and loopback Auth, Firestore, Functions and emulator hub endpoints. Run it from the repository against an isolated emulator directory containing the chosen commit's Functions source and Firestore rules, the matching local dependencies and dummy Functions secrets. Set `MASJID_LEGACY_FIXTURE=7a0f6a3` for the production-era fixture. Repeat with `caf5cef` and that variable unset to check the last committed contract. The script disables background triggers before creating synthetic data to avoid sending topic notifications.

For the Flutter device test, use a disposable Android emulator app or iOS simulator app configured for `demo-masjid-rules` with the local Auth and Firestore emulators. Allow the emulator host in the test app's debug networking configuration. Begin with no support document. Create a synthetic Auth user with an `@example.invalid` address, the boolean admin claim and a matching admin profile in the emulator. Run the test on that device with the fixture email and password:

```powershell
flutter test integration_test/support_contact_test.dart -d <test-device> --dart-define=SUPPORT_TEST_EMAIL=<fixture-email> --dart-define=SUPPORT_TEST_PASSWORD=<fixture-password>
```

The test accepts optional `SUPPORT_AUTH_PORT` and `SUPPORT_FIRESTORE_PORT` Dart defines for non-default emulator ports. It uses a second, signed-out Firebase client to observe the editor's writes. The authorization suite also exercises signed-in members, claim/profile mismatches, list denial and delete denial.

### Historical verification results

| Check | Result |
| --- | --- |
| Flutter static analysis | Passed with zero issues. |
| Flutter test suite | Default build passed 41 tests. The upgraded build passed 40 and skipped one legacy-only test. Coverage includes cache and pending-write suppression, private-read errors, support fallback, publisher enrollment gating, roster controls and error messages. |
| Dart formatting | Ran `dart format .` in a disposable copy of the Flutter sources. Applied formatting to the changed code and preserved pre-existing formatting in unrelated sections. |
| Production-era and previous-commit emulator fixtures | Both passed. Checked ordered public reads as guest and admin, authorized announcement create/edit/delete, denied private/support reads, missing upgrade calls, course/activity/homework saves, manual participant adds, accept/reject transitions, unsupported removal and missing registrations. |
| Android Flutter support-contact integration | Passed in an isolated Android emulator app with two Firebase clients. The existing Auth gate authorized the administrator. The editor created the missing document, updated both fields, and normalized the telephone number. The guest card received both snapshots without reopening. Firestore denied a guest write. |
| Cloud Functions ESLint | Passed. The Functions package has no separate npm test script. |
| Notification logic script | Passed using mock FCM, including recipient paging, all five publication types, replay, shared devices, and cancellation wording. |
| Local deletion script | All 14 checks passed. |
| Auth and Firestore rules suite | Passed for the legacy announcement query, hidden document access, verified admin/profile requirements, support-contact validation and write restrictions. |
| Auth, Firestore, Storage and Functions integration | Passed for title-only news, private covers, restoration, enrollment ownership, opt-out, both participant rosters, concurrent transitions, counters, verified history, erasure and stale administrator tokens. |
| Repository checks | Git whitespace check passed. Native project configuration and the application version were unchanged. The Flutter SDK integration-test package is a development dependency. |

An earlier emulator test found that replacing image metadata alone left an old URL accessible. The final implementation replaces the object and the original URL test passes. All final local checks passed. Real APNs/FCM transport and signed-device behavior remain to be verified on staging devices. Neither store artifact was rebuilt or submitted. Production diagnostics were read-only. The corrected client still needs a signed-device check, including administrator actions on staging. The existing store artifacts do not contain the local corrections.

## Announcement rollout decision

**Staging GO. Production HOLD pending signed-device and staging-bucket verification.** This verification changed local code and demo-emulator data only. The previous read-only production check found two public announcements, one managed cover, and no extra objects in their image directories. The stored cover URL returned HTTP 206. The Storage service agent had the cross-service Firestore role, and a tokenless public homework image read exercised that permission. These observations describe the deployed rules at the time of that check.

| Check | Local result and scope |
| --- | --- |
| Original news contracts | PASS. The announcement screen is identical at `7a0f6a3`, `1028c57`, and `caf5cef`. It orders public documents by `publishedAt`, displays the saved URL with `Image.network`, uploads a new object before the Firestore write, sets `createdBy` at creation, and cleans up the old object after an edit. Both historical backend fixtures passed. That run preceded the direct-delete restriction. The updated editor uses the cleanup callable after a replacement or removal. |
| Uncertain cover identity | PASS. The callable refuses external, malformed, wrong-bucket, cross-announcement, ambiguous and generation-specific URLs. It also refuses conflicting fields, a missing original, or unidentified objects under the announcement's image prefix. The public document and existing objects survive refusal. The function never requests an external URL. |
| Revocation and restoration | PASS for managed covers on the emulators. Tests exercise matching fields, legacy URL-only and path-only records, no cover, concurrent hide requests, replacement-generation conflicts, an occupied destination and interrupted work. Restored bytes match the fixture, the original bearer URL remains unusable after restoration, and the worker can finish after source retirement without another client request. Previously downloaded copies can remain on devices. |
| Authorization and support | PASS. Anonymous and ordinary users cannot edit support. Verified administrators can create and update it. While a hide is pending, clients cannot read or change the private job or edit either announcement document. Storage refuses an administrator's overwrite during the job. The legacy public ordered feed remains readable. |
| Legacy registrations | PASS for request/response compatibility within the tested operations. Both historical fixtures exercised course and activity administration. The candidate backend tests covered submission, manual additions, decisions without the newer expected-status field, verification, and lookup. On Windows the public registration handler used a loopback peer when the emulator HTTP proxy omitted the peer address. Signed-device transport remains open. |
| Android cover editor | PASS in a disposable Android debug app against Auth, Firestore and Storage emulators. A verified administrator previewed a hidden cover using its path, saved a title change with the URL still empty, and removed the cover through the existing dialog. |
| Superseded Play and TestFlight artifacts | Historical binaries were not exercised. Release sign-off covers the new signed candidates and existing data. |

The pre-upgrade registration fixtures document the old payload and record shapes. Keep the historical-record tests for the new backend.

**Staging acceptance.** Use a separate Firebase project and bucket. The cover-only rehearsal needs the Firestore and Storage rules, `cleanupUnreferencedAnnouncementCover`, `cleanupDeletedAnnouncementImage`, `cleanupDeletedHiddenAnnouncementImage`, and `finishHiddenAnnouncementCover`. Enable `setAnnouncementHidden` last. Registration and notification delivery are included in the full staged rehearsal above. The worker listens to creates in `security_announcement_cover_hides/{announcementId}`. Confirm its event binding and its runtime access to list, read, create and conditionally delete objects in the intended bucket. Hold store distribution until those checks pass. Verify real Cloud Storage generation preconditions and version listing on the staging bucket. The emulator does not reproduce the full Cloud Storage versioning and IAM environment. The previous production inventory contained the public cleanup trigger and lacked the hide callable, private cleanup trigger and retry worker.

Exercise the latest staging-targeted clients against synthetic records with the historical field shapes. Repeat the authorized cover operations and check the original URL from a signed-out client after both hide and restore. Verify support editing and second-device refresh on the updated iPhone build.

Refusing to hide a public announcement preserves its public document. A private job can remain after a transient Storage failure or a conflict involving a verified backup. Preserve both objects and the job while resolving the conflict, then retry. If an old URL is external, the backend cannot revoke it. Keep the record public until its publisher has retired the external URL and reconciled the managed cover. No automatic cleanup deletes ambiguous files.

The combined Firebase command above also runs `scripts/test-announcement-covers-local.cjs`. It tests current and retired URLs through the loopback Storage endpoint. For the native editor regression, use a disposable client configured for `demo-cover-editor`, with Auth on 9141, Firestore on 8141, Functions on 5141 and Storage on 9241. Seed a synthetic verified administrator and a hidden record at `hidden_announcements/editor-fixture` with an empty `imageUrl` and a PNG at `announcements/editor-fixture/images/fixture.png`. Supply the synthetic credentials through `COVER_TEST_EMAIL` and `COVER_TEST_PASSWORD` Dart defines when running `integration_test/announcement_cover_editor_test.dart`.

### Files changed for this verification repair

| Scope | Files |
| --- | --- |
| Cover retirement, cleanup and manual visibility | `functions/announcement_visibility.js`, `functions/index.js` |
| Pending-job and cover access | `firestore.rules`, `storage.rules` |
| Private edit preview and replacement | `lib/screens/announcements_page.dart` |
| Firebase regressions | `scripts/test-announcement-covers-local.cjs`, `scripts/test-firebase-local.cjs`, `scripts/test-public-content-rules-local.cjs` |
| Native editor regression | `integration_test/announcement_cover_editor_test.dart` |
| Release evidence | `PRODUCTION/APP-IMPROVEMENTS-ROLLOUT.md` |

## Files changed for the compatibility repair

| Scope | Files |
| --- | --- |
| Feature gate and publication enrollment | `lib/services/backend_release.dart`, `lib/services/public_installation.dart` |
| News and support | `lib/screens/announcements_page.dart`, `lib/widgets/support_contact_card.dart` |
| Program cards and counts | `lib/screens/courses_page.dart`, `lib/screens/activities_page.dart` |
| Rosters and participant guidance | `lib/screens/course_registrations_page.dart`, `lib/screens/activity_registrations_page.dart`, `lib/screens/course_registration_dialog.dart`, `lib/screens/activity_registration_dialog.dart`, `lib/widgets/registration_privacy_actions.dart` |
| Callable payloads and error messages | `lib/services/courses_service.dart`, `lib/services/activities_service.dart` |
| Regression coverage | `test/firebase_compatibility_test.dart`, `test/publication_ui_test.dart`, `scripts/test-legacy-backend-local.cjs` |
| Rollout and evidence | `PRODUCTION/APP-IMPROVEMENTS-ROLLOUT.md` |

## Files across the original improvements and repair

| File | Change |
| --- | --- |
| `lib/services/backend_release.dart` | Updated backend for both release builds and an explicit local diagnostic override. |
| `lib/screens/course_registration_dialog.dart`, `lib/screens/activity_registration_dialog.dart` | Participant guidance when notifications are unavailable. |
| `test/firebase_compatibility_test.dart` | Public/private feed isolation, cache and pending-write handling, support fallback, enrollment gating, roster menu and missing-record errors. |
| `scripts/test-legacy-backend-local.cjs` | Exercises established callable and rules contracts in isolated historical fixtures. |
| `lib/main.dart` | Responsive six-destination navigation and debug Storage emulator wiring. |
| `lib/screens/account_settings_page.dart` | Physical-corner Settings controls and integration of the live support card. |
| `lib/widgets/support_contact_card.dart` | Realtime contact view, input normalization, validation and conflict-aware editing. |
| `lib/screens/announcements_page.dart` | Separate public and staff feeds, title-only forms, recorded lessons, and visibility controls. |
| `lib/screens/course_registrations_page.dart` | Course roster actions and removed status. |
| `lib/screens/activity_registrations_page.dart` | Activity roster actions and removed status. |
| `lib/widgets/registration_privacy_actions.dart` | Shared primary decisions and separate menu for verified privacy operations. |
| `lib/screens/courses_page.dart` | Removed status in the participant's course inbox. |
| `lib/screens/activities_page.dart` | Removed status in the participant's activity inbox. |
| `lib/services/courses_service.dart` | Expected registration state and publishing-device binding. |
| `lib/services/activities_service.dart` | Expected registration state and publishing-device binding. |
| `lib/services/homework_service.dart` | Publishing-device binding before visible homework saves. |
| `lib/services/public_installation.dart` | Separate installation credential and serialized enrollment/ownership changes. |
| `lib/services/public_notifications_service.dart` | Synchronization on auth changes, permission changes, rotation, opt-out and app resume. |
| `lib/privacy_notice_ar.dart` | Arabic disclosure for subscription ownership, opt-out and administrative retention. |
| `functions/announcement_visibility.js` | Authorized visibility move, recoverable cover replacement, cleanup and restore suppression. |
| `functions/public_notifications.js` | Enrollment, publisher exclusion and per-installation delivery. |
| `functions/registration_privacy.js` | Shared transaction-safe decisions and removal notification wording. |
| `functions/registration_capacity.js` | Recount when stored inventory cannot support the decrement. |
| `functions/courses.js` | Integrates logical removal, guards manual reactivation, returns removed state to verified devices. |
| `functions/activities.js` | Integrates the same protections for activities and trips. |
| `functions/index.js` | Registers the announcement functions, omits automatic content schedules, and erases administrator-owned push credentials during account deletion. |
| `firestore.rules` | Verified administrator writes, protected hidden records and exact-document support contact access. |
| `storage.rules` | Cover reads follow public document availability. Stale clients cannot delete a hidden record's current cover. |
| `firebase.json` | Local Storage emulator port. |
| `test/publication_ui_test.dart` | Arabic layout, scaling, roles, themes, forms and participant controls. |
| `scripts/test-public-content-rules-local.cjs` | Emulator authorization tests for news and support contacts. |
| `scripts/test-notifications-local.cjs` | Mock delivery for each publication type, audience changes, paged delivery and removal notifications. |
| `scripts/test-registration-privacy-local.cjs` | Concurrent logical removal, seat counts, verified inbox and permanent erasure integration. |
| `scripts/test-firebase-local.cjs` | Visibility, media, enrollment and administrator erasure integration on a demo project. |
| `scripts/test-stale-admin-token.cjs` | Uses the local emulator project's ID when supplied. |
| `PRODUCTION/APP-IMPROVEMENTS-ROLLOUT.md` | Implementation notes, changed files, verification and staged release procedure. |
