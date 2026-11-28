import '../auth/auth_gate.dart';
import '../widgets/registration_roster.dart';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:material_ui/material_ui.dart';

import '../models/activity_item.dart';
import '../services/activities_service.dart';

class ActivityRegistrationsPage extends StatefulWidget {
  final ActivityItem activity;
  const ActivityRegistrationsPage({super.key, required this.activity});

  @override
  State<ActivityRegistrationsPage> createState() =>
      _ActivityRegistrationsPageState();
}

class _ActivityRegistrationsPageState extends State<ActivityRegistrationsPage> {
  late final Stream<QuerySnapshot<Map<String, dynamic>>> _stream;

  @override
  void initState() {
    super.initState();
    _stream = FirebaseFirestore.instance
        .collection('activity_registrations')
        .where('activityId', isEqualTo: widget.activity.id)
        .snapshots(includeMetadataChanges: true);
  }

  @override
  Widget build(BuildContext context) => AuthGate(
    appBuilder: (isAdmin) => isAdmin
        ? RegistrationRoster(
            title: widget.activity.title,
            stream: _stream,
            addParticipant: (name, phone) => ActivitiesService.addParticipant(
              widget.activity.id,
              name,
              phone,
            ),
            decide: (id, decision, status) => ActivitiesService.decide(
              widget.activity.id,
              id,
              decision,
              status,
            ),
            errorMessage: ActivitiesService.error,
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
