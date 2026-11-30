# Registration privacy and release checks

## Registration ownership and seats

A registration created by the current guest app is immediately readable in **تسجيلاتي** on the originating installation. The server requires both the installation key and the secure inbox credential. A legacy row without its inbox digest or a staff-entered row has no guest read access. A duplicate submission does not transfer ownership.

Pending and accepted participants each occupy one seat. Rejected, withdrawn, cancelled, removed and erased registrations occupy none. The app serializes seat changes on the private count document for the selected program. The per-installation active-seat limits are eight per course and ten per activity or trip. An operator can handle a support request for withdrawal or erasure after establishing the requester's authority independently.

## Rollout for the secure inbox and seat counters

- Update the registration callables in `us-central1`: `registerForCourse`, `registerForActivity`, `myCourseRegistrations`, `myActivityRegistrations`, `decideCourseRegistration`, `decideActivityRegistration`, `adminAddCourseParticipant`, `adminAddActivityParticipant`, `saveCourse`, `saveActivity`, `reconcileCourseCounts`, `syncCourseDeviceToken` and `syncActivityDeviceToken`.
- Update the registration delivery workers in `me-west1`: `notifyAutomaticCourseDecision`, `notifyAutomaticActivityDecision`, `recoverCourseDecisionDelivery` and `recoverActivityDecisionDelivery`.
- Retire `manageCourseRegistration` and `manageActivityRegistration` in `us-central1` if deployed. The new inbox and the staff roster do not call either endpoint.
- Patch iOS and Android release `1.0.0+4` and republish the updated legal text to Hosting target `legal`. This change uses the existing native credential storage and Firestore rules.

## Rollout for public availability, roster removal and announcement title choice

1. Deploy the new `me-west1` deletion triggers `notifyCourseParticipantRemoval` and `notifyActivityParticipantRemoval` before enabling the new roster action. Update `recoverCourseDecisionDelivery` and `recoverActivityDecisionDelivery` for externally recorded withdrawals.
2. In `us-central1`, update `registerForCourse`, `registerForActivity`, `adminAddCourseParticipant`, `adminAddActivityParticipant`, `decideCourseRegistration`, `decideActivityRegistration`, `myCourseRegistrations`, `myActivityRegistrations`, `saveCourse`, `saveActivity`, `reconcileCourseCounts`, `notifyNewAnnouncement` and `notifyHiddenAnnouncement`.
3. From the repository root, with authorized Application Default Credentials and no `FIRESTORE_EMULATOR_HOST`, run `node scripts/recount-registration-seats.cjs masjid-khalid-app --initialize-availability` once. This initializes older programs from their rosters and preserves the manual open setting. It is safe to retry.
4. Verify completion with read-only access. The initialization command prints no success summary, so check that its exit code is zero. Enumerate every document in both `courses` and `activities` (trips are in `activities`) and confirm each has a Boolean `isFull`. Filtering for `isFull == false` would miss documents without the field. For programs with a positive capacity, the flag must equal `pendingCount + acceptedCount >= capacity` using the matching private `course_counts` or `activity_counts` document. An uncapped program must have `isFull == false`. A newly created empty program may have no private counter yet. Spot-check against the non-removed roster and compare a manually closed program's `isOpen` with its pre-run value. If interrupted, rerun the same command. It skips programs that already have a Boolean flag.
5. Stage and verify Shorebird patches against iOS and Android `1.0.0+4`. This rollout uses the existing rules, indexes, Hosting content and native dependencies.

Confirmed individual removal deletes the private registration and retains a private, program-specific name digest for duplicate prevention until program deletion. If the row has a push destination, its private delivery job holds the destination until delivery processing finishes or program cleanup removes it.

## Removing fictional records in Firebase Console

1. In project **masjid-khalid-app**, close registration for the specific program and pause staff roster changes. Record its document ID and previous open setting.
2. Filter **course_registrations** by **courseId**, or **activity_registrations** by **activityId**, using that exact ID. Confirm the participant and program before deleting only the intended documents. To retain an authorized withdrawal, set its status to **withdrawn** instead. Leave the parent, security collections and count documents intact.
3. Console edits bypass application transactions. From the repository root, with the Functions dependencies installed and authorized Application Default Credentials for the production project, run the corresponding command below. For production, leave FIRESTORE_EMULATOR_HOST unset.

```text
node scripts/recount-registration-seats.cjs masjid-khalid-app course COURSE_ID
node scripts/recount-registration-seats.cjs masjid-khalid-app activity ACTIVITY_ID
```

4. Compare the reported pending, accepted and rejected totals with the remaining roster. Available seats equal capacity minus pending minus accepted. If all fictional rows were removed the three totals should be zero. Restore the program's prior open setting only after the totals match. Repeat separately for every affected program. The recount is safe to retry and synchronizes the selected program's private counter and public full indicator.

## Retention decisions for the publisher

| Records | Implemented behavior | Decision outstanding |
|---|---|---|
| Pending, accepted, rejected and withdrawn registrations | Authorized individual erasure or retryable cascade after deleting the parent. Closing or hiding a program preserves the records. | Pending seats have no automatic expiry. Decide when staff should review abandoned reservations and whether a future expiry policy is appropriate. Set retention by purpose after program end and for abandoned requests. Assign the person responsible for requests and response times. |
| Installation credentials, FCM tokens, and delivery metadata | The mobile installation keeps its existing local key. Registrations store a hash, an optional push token and delivery state. Confirmed invalid tokens are cleared from processed records. Individual erasure removes that record’s credentials and delivery state. | Set token inactivity limits, review shared-device and backup policy, and decide how to process installations that never return. |
| Staff identities, recovery email and verification/reset records | The existing self-deletion worker removes Auth and associated recovery records. Expiration checks limit token use. Published content and staff attribution can survive account deletion. | Approve attribution, expired-record cleanup and any operational retention exceptions. |
| Rate limits, operational logs, backups, restore copies and public delivery ledger | App-level expiry checks and delivery deduplication do not prove infrastructure deletion. | Confirm actual IAM, log destinations, enabled TTL policies, backup windows, restore procedures and access. Approve schedules before enabling deletion. |
| Minors and religious-program participation | Forms remind public and staff submitters of third-party and guardian permission. | Approve audience, territories, guardian authority and evidence, media rights, and whether attendance is used to infer religious belief. Collect only evidence necessary for the approved process. |

## Evidence for the store forms

The app collects contact and participation data and links registration decisions to a named person and installation. Optional staff recovery email, staff identifiers, published media and text, installation and notification identifiers, and service diagnostics also need consideration. An activity or course name and participant name are excluded from private push payloads. A public news alert still contains public content. Firebase processes service metadata. Shorebird patch-enabled builds also communicate per-installation update information.

Complete Google Play Data Safety and Apple App Privacy using the shipped SDKs, actual processor contracts, purpose, linkage, and audience. The publisher must confirm any sharing exception, tracking answer, security assurance, or sensitive-data classification. Review the [Google Play definitions](https://support.google.com/googleplay/android-developer/answer/10787469), [Apple definitions](https://developer.apple.com/app-store/app-privacy-details/), [Firebase Android disclosures](https://firebase.google.com/docs/android/play-data-disclosure), [Firebase Apple disclosures](https://firebase.google.com/docs/ios/app-store-data-collection), and [Shorebird collection](https://docs.shorebird.dev/system/what-shorebird-collects/).

## Verification outside the local suite

- On shared Android and iOS devices, exercise sign-out, revoked staff access with a roster open, offline transitions, process restart, and backup/restore. Staff roster views require a server-confirmed role and snapshot. This UI protection does not erase historical Firestore disk caches, OS backups, screenshots, or another person’s access to a shared unlocked installation.
- Test FCM/APNs token rotation, opt-out, lock-screen previews and delivery after interruption on physical devices. Known completed sends are suppressed. Verify the course and activity decision-recovery triggers can resume pending work if the callable is interrupted. When FCM acceptance is uncertain, the app retains verified in-app status as the fallback. A provider acknowledgment does not guarantee display.
- Before enabling the new client, verify the deployed Functions, existing rules, actual peer IP handling, queries/indexes, event retries and service permissions with designated synthetic records. Upgrade backend ownership checks before rolling out the updated clients. Coordinate backend, compatible clients and legal hosting. Verify the rendered privacy, terms, support and deletion URLs after publication and exercise the monitored support route.
- Check production backup and log settings separately. A live record deletion does not purge existing backups or mail already sent. Review receipts, media download links, and retained staff attribution before completing the store declarations.
