import 'package:flutter/foundation.dart' show kReleaseMode;

/// Both store builds use the same backend contract. Local diagnostics can
/// explicitly select the pre-upgrade backend before the production cutover.
const upgradedFirebaseBackend =
    kReleaseMode ||
    bool.fromEnvironment('MASJID_UPGRADED_FIREBASE', defaultValue: true);
