# Registration decision correction – local-only package

Contents: 7 complete user-supplied files (the two JS entrypoints are unchanged),
plus one guarded PowerShell fix for the locally installed helper
`functions/registration_privacy.js`, which was NOT uploaded.

Required behavior:
- pending -> accepted/rejected
- accepted -> rejected (releases a seat)
- rejected -> accepted (only if capacity and installation limits allow it)
- existing selected decision: no change
- removed/withdrawn/unverified: cannot be changed via roster
- current status always sent as expectedStatus; server rejects stale state
- manual addition remains available
- compact pastel buttons and white cards in light mode remain intact

Install from the Flutter project root in Windows PowerShell:

1. Back up or commit current work.
2. Expand the archive into the project root, e.g.:
   Expand-Archive -LiteralPath "$env:USERPROFILE\Downloads\masjid_registration_decision_fix.zip" -DestinationPath . -Force
3. Run shared-handler guarded patch:
   .\scripts\apply_registration_decision_fix.ps1
4. Validate:
   node --check .\functions\courses.js
   node --check .\functions\activities.js
   node --check .\functions\registration_privacy.js
   flutter analyze
5. Test both directions on Firebase staging first. No Firebase deployment
   or Shorebird release was performed by this package.

CAUTION: Do not deploy to production without tests of concurrent changes,
capacity/full rosters, counters, authentication, and notifications. The helper
must be patched and deployed for both directions to work. The unmodified
server helper on GitHub/main only supports prior decisions when
expectedStatus is omitted; omitting expectedStatus from the client would
weaken stale-write protection, so this package keeps it.
