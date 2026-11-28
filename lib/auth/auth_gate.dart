import 'dart:async';

import '../services/admin_directory.dart';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:material_ui/material_ui.dart';

bool serverConfirmedStaffData({
  required bool fromCache,
  required bool pendingWrites,
}) => !fromCache && !pendingWrites;

/// Keeps privileged content closed until Auth and the live profile agree.
class AuthGate extends StatefulWidget {
  final Widget Function(bool isAdmin) appBuilder;

  const AuthGate({super.key, required this.appBuilder});

  @override
  State<AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends State<AuthGate> {
  StreamSubscription<User?>? _authSubscription;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? _profileSubscription;
  bool _isAdmin = false;
  int _authCheck = 0;

  @override
  void initState() {
    super.initState();
    _authSubscription = FirebaseAuth.instance.idTokenChanges().listen(
      _onAuthChanged,
      onError: (Object error) => _onAuthChanged(null),
    );
  }

  Future<void> _onAuthChanged(User? user) async {
    final check = ++_authCheck;
    final previous = _profileSubscription;
    _profileSubscription = null;

    // Revoke privileged UI immediately; the public app remains mounted.
    if (_isAdmin) setState(() => _isAdmin = false);
    await previous?.cancel();
    if (!mounted || check != _authCheck || user == null) return;

    try {
      final token = await user.getIdTokenResult();
      if (!mounted ||
          check != _authCheck ||
          FirebaseAuth.instance.currentUser?.uid != user.uid ||
          token.claims?['admin'] != true) {
        return;
      }

      var profileVersion = 0;
      _profileSubscription = FirebaseFirestore.instance
          .collection('users')
          // Listing users requires a current administrator role. Revocation
          // therefore invalidates this listener even if the row was locally absent.
          .where(FieldPath.documentId, isEqualTo: user.uid)
          .snapshots(includeMetadataChanges: true)
          .listen(
            (snapshot) async {
              final version = ++profileVersion;
              if (!mounted ||
                  check != _authCheck ||
                  FirebaseAuth.instance.currentUser?.uid != user.uid) {
                return;
              }
              final confirmed = serverConfirmedStaffData(
                fromCache: snapshot.metadata.isFromCache,
                pendingWrites: snapshot.metadata.hasPendingWrites,
              );
              final profile = snapshot.docs.firstOrNull;
              final allowed = confirmed && profile?.data()['role'] == 'admin';
              if (_isAdmin != allowed) {
                setState(() => _isAdmin = allowed);
              }
              if (!confirmed || profile != null) return;
              // A resumed listener can retain a local missing-document marker.
              // Recheck that specific UID before allowing privileged UI.
              try {
                final active = await AdminDirectory.current().hasAdminRole(
                  user.uid,
                  await user.getIdToken(),
                );
                if (active &&
                    mounted &&
                    check == _authCheck &&
                    version == profileVersion &&
                    FirebaseAuth.instance.currentUser?.uid == user.uid) {
                  setState(() => _isAdmin = true);
                }
              } catch (_) {
                // Stay in public mode until the live profile can be verified.
              }
            },
            onError: (Object error) {
              ++profileVersion;
              if (mounted && check == _authCheck && _isAdmin) {
                setState(() => _isAdmin = false);
              }
            },
          );
    } catch (_) {
      // If credentials/profile cannot be verified, stay in public mode.
    }
  }

  @override
  void dispose() {
    ++_authCheck;
    _authSubscription?.cancel();
    _profileSubscription?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.appBuilder(_isAdmin);
}
