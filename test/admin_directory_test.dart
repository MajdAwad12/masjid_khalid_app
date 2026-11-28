import 'dart:convert';

import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:masjid_khalid_app/services/admin_directory.dart';

void main() {
  final directory = AdminDirectory(
    Uri.parse(
      'https://firestore.googleapis.com/v1/projects/example/databases/(default)/documents',
    ),
  );
  const alice = 'example-uid';

  test(
    'Role is read from the exact UID using the signed-in user token',
    () async {
      for (final (status, role, allowed) in [
        (200, 'admin', true),
        (200, 'disabled', false),
        (200, null, false),
        (404, null, false),
      ]) {
        await http.runWithClient(
          () async {
            expect(await directory.hasAdminRole(alice, 'test-token'), allowed);
          },
          () => MockClient((request) async {
            expect(request.method, 'GET');
            expect(request.url.path, endsWith('/users/$alice'));
            expect(request.url.queryParameters, {'mask.fieldPaths': 'role'});
            expect(request.headers['Authorization'], 'Bearer test-token');
            return http.Response(
              jsonEncode({
                'fields': {
                  if (role != null) 'role': {'stringValue': role},
                },
              }),
              status,
            );
          }),
        );
      }
    },
  );

  test('Directory reads all remote admin rows, including legacy nameless records', () async {
    await http.runWithClient(
      () async {
        expect(await directory.list('test-token'), [
          (uid: alice, username: 'admin1'),
          (uid: 'other', username: ''),
        ]);
      },
      () => MockClient((request) async {
        expect(request.method, 'POST');
        expect(request.url.path, endsWith('/documents:runQuery'));
        expect(request.headers['Authorization'], 'Bearer test-token');
        final query = jsonDecode(request.body)['structuredQuery'];
        expect(query['from'], [
          {'collectionId': 'users'},
        ]);
        expect(query['where']['fieldFilter'], {
          'field': {'fieldPath': 'role'},
          'op': 'EQUAL',
          'value': {'stringValue': 'admin'},
        });
        return http.Response(
          jsonEncode([
            {
              'document': {
                'name':
                    'projects/example/databases/(default)/documents/users/$alice',
                'fields': {
                  'username': {'stringValue': 'admin1'},
                },
              },
            },
            {
              'document': {
                'name': 'projects/example/databases/(default)/documents/users/other',
              },
            },
            {'readTime': '2026-11-28T19:26:25Z'},
          ]),
          200,
        );
      }),
    );
  });

  test(
    'Missing token, denied access and unavailable server fail closed',
    () async {
      await http.runWithClient(
        () async {
          await expectLater(
            directory.list(null),
            throwsA(isA<FirebaseException>()),
          );
        },
        () => MockClient((_) async => fail('Request without user credentials')),
      );
      for (final code in [401, 403, 503]) {
        await http.runWithClient(() async {
          await expectLater(
            directory.hasAdminRole(alice, 'test-token'),
            throwsA(isA<FirebaseException>()),
          );
          await expectLater(
            directory.list('test-token'),
            throwsA(isA<FirebaseException>()),
          );
        }, () => MockClient((_) async => http.Response('{}', code)));
      }
    },
  );
}
