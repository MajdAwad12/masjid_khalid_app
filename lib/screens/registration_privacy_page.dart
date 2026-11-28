import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:material_ui/material_ui.dart';

import '../auth/auth_gate.dart';
import '../widgets/registration_privacy_actions.dart';

class RegistrationPrivacyPage extends StatelessWidget {
  const RegistrationPrivacyPage({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('خصوصية التسجيلات')),
    body: AuthGate(
      appBuilder: (isAdmin) => isAdmin
          ? const _PrivacySearch()
          : const Center(child: Text('يلزم اتصال بالخادم وصلاحية إدارة نشطة.')),
    ),
  );
}

class _PrivacySearch extends StatefulWidget {
  const _PrivacySearch();
  @override
  State<_PrivacySearch> createState() => _PrivacySearchState();
}

class _PrivacySearchState extends State<_PrivacySearch> {
  bool course = true;
  String name = '';
  Stream<QuerySnapshot<Map<String, dynamic>>>? matches;

  void _search() {
    final value = name.trim();
    if (value.isEmpty) return;
    setState(
      () => matches = FirebaseFirestore.instance
          .collection(
            course ? 'course_registrations' : 'activity_registrations',
          )
          .where('fullName', isEqualTo: value)
          .snapshots(includeMetadataChanges: true),
    );
  }

  @override
  Widget build(BuildContext context) => ListView(
    padding: const EdgeInsets.all(20),
    children: [
      SegmentedButton<bool>(
        segments: const [
          ButtonSegment(value: true, label: Text('الدورات')),
          ButtonSegment(value: false, label: Text('الأنشطة والرحلات')),
        ],
        selected: {course},
        onSelectionChanged: (values) => setState(() {
          course = values.single;
          matches = null;
        }),
      ),
      TextField(
        maxLength: 80,
        decoration: const InputDecoration(labelText: 'الاسم الكامل كما سُجّل'),
        textInputAction: TextInputAction.search,
        onChanged: (value) {
          name = value;
          if (matches != null) setState(() => matches = null);
        },
        onSubmitted: (_) => _search(),
      ),
      FilledButton(onPressed: _search, child: const Text('بحث')),
      if (matches != null)
        StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
          key: ObjectKey(matches),
          stream: matches,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return const Text('تعذر تحميل بيانات التسجيل.');
            }
            final results = snapshot.data;
            if (results == null) return const LinearProgressIndicator();
            if (!serverConfirmedStaffData(
              fromCache: results.metadata.isFromCache,
              pendingWrites: results.metadata.hasPendingWrites,
            )) {
              return const Text('يلزم اتصال بالخادم لعرض بيانات المشاركين.');
            }
            if (results.docs.isEmpty) {
              return const Text('لا توجد تسجيلات بهذا الاسم.');
            }
            return Column(
              children: [for (final doc in results.docs) _result(doc)],
            );
          },
        ),
    ],
  );

  Widget _result(QueryDocumentSnapshot<Map<String, dynamic>> doc) {
    final data = doc.data();
    final kind = course ? 'course' : 'activity';
    final id = data['${kind}Id'];
    if (id is! String || id.isEmpty) return const SizedBox.shrink();
    final title = data['${kind}Title']?.toString() ?? '';
    final name = data['fullName'].toString();
    final phone = data['phone']?.toString() ?? '';
    return Card(
      key: ValueKey(doc.reference.path),
      child: ListTile(
        title: Text('$name — ${title.isEmpty ? id : title}'),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (phone.isNotEmpty) Text('رقم الهاتف: $phone'),
            Text('معرّف البرنامج: $id'),
            RegistrationPrivacyActions(
              course: course,
              parentId: id,
              registrationId: doc.id,
              needsVerification:
                  data['deviceKeyHash'] != null &&
                  data['deviceVerified'] != true,
              name: '$name — ${title.isEmpty ? id : title}',
            ),
          ],
        ),
      ),
    );
  }
}
