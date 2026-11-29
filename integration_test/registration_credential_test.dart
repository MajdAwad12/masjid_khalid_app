import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:masjid_khalid_app/services/registration_credential.dart';
import 'package:shared_preferences/shared_preferences.dart';
// Use the same pure-Dart digest pinned in the released app.
// ignore: depend_on_referenced_packages
import 'package:crypto/crypto.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('device inbox credential survives reopening the app', (_) async {
    final keys = await Future.wait([
      registrationCredential(),
      registrationCredential(),
    ]);
    expect(keys.first, matches(RegExp(r'^[a-f0-9]{64}$')));
    expect(keys.last == keys.first, isTrue);
    expect(await registrationCredential() == keys.first, isTrue);
    // Run twice on the same test installation to cover a full process restart.
    // Store only the digest in the test fixture, never the bearer credential.
    const fixture = 'qa_registration_inbox_digest';
    final prefs = await SharedPreferences.getInstance();
    final fingerprint = sha256.convert(keys.first.codeUnits).toString();
    final previous = prefs.getString(fixture);
    if (previous == null) {
      expect(await prefs.setString(fixture, fingerprint), isTrue);
    } else {
      expect(previous == fingerprint, isTrue);
    }
  });
}
