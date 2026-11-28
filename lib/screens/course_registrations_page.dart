import '../services/backend_release.dart';
import '../auth/auth_gate.dart';
import '../widgets/registration_roster.dart';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:material_ui/material_ui.dart';

import '../models/course.dart';
import '../services/courses_service.dart';

class CourseRegistrationsPage extends StatefulWidget {
  final Course course;

  const CourseRegistrationsPage({super.key, required this.course});

  @override
  State<CourseRegistrationsPage> createState() =>
      _CourseRegistrationsPageState();
}

class _CourseRegistrationsPageState extends State<CourseRegistrationsPage> {
  late final Stream<QuerySnapshot<Map<String, dynamic>>> _stream;

  @override
  void initState() {
    super.initState();
    _stream = FirebaseFirestore.instance
        .collection('course_registrations')
        .where('courseId', isEqualTo: widget.course.id)
        .snapshots(includeMetadataChanges: true);
    // Upgrade counters in legacy courses from the actual registration records.
    if (widget.course.rejectedCount == 0) {
      _ensureCounts();
    }
  }

  Future<void> _ensureCounts() async {
    try {
      final doc = await FirebaseFirestore.instance
          .collection(upgradedFirebaseBackend ? 'course_counts' : 'courses')
          .doc(widget.course.id)
          .get(const GetOptions(source: Source.server));
      final missingCounts = upgradedFirebaseBackend
          ? !doc.exists
          : doc.exists && !(doc.data()?.containsKey('rejectedCount') ?? false);
      if (missingCounts) {
        await CoursesService.reconcileCounts(widget.course.id);
      }
    } catch (_) {
      // List still loads. An admin can trigger reconciliation separately.
    }
  }

  @override
  Widget build(BuildContext context) => AuthGate(
    appBuilder: (isAdmin) => isAdmin
        ? RegistrationRoster(
            title: widget.course.title,
            stream: _stream,
            addParticipant: (name, phone) =>
                CoursesService.addParticipant(widget.course.id, name, phone),
            decide: (id, decision, status) => CoursesService.decide(
              courseId: widget.course.id,
              registrationId: id,
              decision: decision,
              expectedStatus: status,
            ),
            errorMessage: CoursesService.errorMessage,
          )
        : Scaffold(
            appBar: AppBar(),
            body: const Center(
              child: Text(
                'يلزم اتصال بالخادم وصلاحية إدارة نشطة لعرض القائمة.',
              ),
            ),
          ),
  );
}
