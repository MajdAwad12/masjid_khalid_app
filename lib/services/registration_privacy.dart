import 'package:cloud_functions/cloud_functions.dart';

import 'registration_credential.dart';

class RegistrationInbox {
  const RegistrationInbox(this.entries);

  factory RegistrationInbox.fromPage(Map<String, dynamic> page) =>
      RegistrationInbox(
        (page['registrations'] as List)
            .whereType<Map>()
            .where((item) => item['installationAccess'] == true)
            .map((item) => Map<String, dynamic>.from(item))
            .toList(),
      );

  final List<Map<String, dynamic>> entries;
}

Future<void> _readPages(
  String endpoint,
  Map<String, dynamic> arguments,
  void Function(Map<String, dynamic>) read,
) async {
  final callable = FirebaseFunctions.instanceFor(region: 'us-central1')
      .httpsCallable(endpoint);
  String? cursor;
  do {
    final result = await callable.call({...arguments, 'cursor': ?cursor});
    final page = Map<String, dynamic>.from(result.data as Map);
    read(page);
    final next = page['nextCursor'] as String?;
    if (next != null && cursor != null && next.compareTo(cursor) <= 0) {
      throw StateError('Invalid registration cursor');
    }
    cursor = next;
  } while (cursor != null);
}

Future<RegistrationInbox> readRegistrationInbox(
  String endpoint,
  String deviceKey,
) async {
  final entries = <Map<String, dynamic>>[];
  await _readPages(
    endpoint,
    {'deviceKey': deviceKey, 'inboxKey': await registrationCredential()},
    (page) {
      entries.addAll(RegistrationInbox.fromPage(page).entries);
    },
  );
  return RegistrationInbox(entries);
}

Future<void> submitRegistration(
  String endpoint,
  Map<String, dynamic> data,
) async {
  final credential = await registrationCredential();
  try {
    await FirebaseFunctions.instanceFor(region: 'us-central1')
        .httpsCallable(endpoint)
        .call({...data, 'inboxKey': credential});
  } on FirebaseFunctionsException catch (error) {
    // Older servers return a distinct duplicate error during a rolling release.
    if (error.code != 'already-exists') rethrow;
  }
}

Future<void> syncRegistrationToken(
  String endpoint,
  String deviceKey,
  String token,
) => _readPages(endpoint, {'deviceKey': deviceKey, 'fcmToken': token}, (_) {});
