import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:http/http.dart' as http;

typedef AdminEntry = ({String uid, String username});

/// Direct Firestore reads for the admin profile and directory. These use the
/// signed-in user's Firebase ID token, so the usual Firestore rules apply.
class AdminDirectory {
  const AdminDirectory(this.documents);
  final Uri documents;

  factory AdminDirectory.current() {
    final db = FirebaseFirestore.instance;
    final settings = db.settings;
    final path =
        '/v1/projects/${db.app.options.projectId}/databases/${db.databaseId}/documents';
    final host = settings.host ?? 'firestore.googleapis.com';
    return AdminDirectory(
      settings.sslEnabled == false
          ? Uri.http(host, path)
          : Uri.https(host, path),
    );
  }

  Map<String, String> _headers(String? token) {
    if (token == null || token.isEmpty) {
      throw FirebaseException(
        plugin: 'cloud_firestore',
        code: 'unauthenticated',
      );
    }
    return {
      'Authorization': 'Bearer $token',
      'Content-Type': 'application/json',
    };
  }

  dynamic _decode(http.Response response) {
    if (response.statusCode != 200) {
      throw FirebaseException(
        plugin: 'cloud_firestore',
        code: switch (response.statusCode) {
          401 => 'unauthenticated',
          403 => 'permission-denied',
          _ => 'unavailable',
        },
      );
    }
    return jsonDecode(utf8.decode(response.bodyBytes));
  }

  Future<bool> hasAdminRole(String uid, String? idToken) async {
    final url = documents.replace(
      pathSegments: [...documents.pathSegments, 'users', uid],
      queryParameters: {'mask.fieldPaths': 'role'},
    );
    final response = await http
        .get(url, headers: _headers(idToken))
        .timeout(const Duration(seconds: 12));
    if (response.statusCode == 404) return false;
    return _decode(response)['fields']?['role']?['stringValue'] == 'admin';
  }

  Future<List<AdminEntry>> list(String? idToken) async {
    final url = documents.replace(path: '${documents.path}:runQuery');
    final response = await http
        .post(
          url,
          headers: _headers(idToken),
          body: jsonEncode({
            'structuredQuery': {
              'from': [
                {'collectionId': 'users'},
              ],
              'where': {
                'fieldFilter': {
                  'field': {'fieldPath': 'role'},
                  'op': 'EQUAL',
                  'value': {'stringValue': 'admin'},
                },
              },
              'select': {
                'fields': [
                  {'fieldPath': 'username'},
                ],
              },
            },
          }),
        )
        .timeout(const Duration(seconds: 12));
    final rows = _decode(response) as List;
    return [
      for (final row in rows)
        if (row['document'] case final Map doc)
          (
            uid: (doc['name'] as String).split('/').last,
            username:
                doc['fields']?['username']?['stringValue'] as String? ?? '',
          ),
    ];
  }
}
