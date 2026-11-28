import '../services/backend_release.dart';
import '../auth/auth_gate.dart';
import '../widgets/registration_privacy_actions.dart';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:material_ui/material_ui.dart';

import '../models/course.dart';
import '../services/courses_service.dart';
import '../widgets/course_status_badge.dart';

class CourseRegistrationsPage extends StatefulWidget {
  final Course course;

  const CourseRegistrationsPage({super.key, required this.course});

  @override
  State<CourseRegistrationsPage> createState() =>
      _CourseRegistrationsPageState();
}

class _CourseRegistrationsPageState extends State<CourseRegistrationsPage> {
  late final Stream<QuerySnapshot<Map<String, dynamic>>> _stream;
  String? _busyId;
  String _statusFilter = 'all';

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

  void _notice(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _decide(
    String registrationId,
    String decision,
    String expectedStatus,
  ) async {
    if (_busyId != null) return;
    final label = decision == 'accepted' ? 'قبول' : 'رفض';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('$label التسجيل'),
        content: const Text('هل تريد تأكيد القرار؟'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('تأكيد'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _busyId = registrationId);
    try {
      final notified = await CoursesService.decide(
        courseId: widget.course.id,
        registrationId: registrationId,
        decision: decision,
        expectedStatus: expectedStatus,
      );
      _notice(
        notified
            ? 'تم حفظ القرار وطلب إرسال الإشعار'
            : 'تم حفظ القرار دون إرسال إشعار.',
      );
    } catch (error) {
      _notice(CoursesService.errorMessage(error));
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Widget _filterChip(String filter, String label, int count) {
    final selected = _statusFilter == filter;
    final color = filter == 'accepted'
        ? CourseStatusBadge.accepted(context)
        : filter == 'rejected'
        ? CourseStatusBadge.rejected(context)
        : CourseStatusBadge.pending(context);
    return ChoiceChip(
      label: Text('$label ($count)'),
      selected: selected,
      selectedColor: color.withValues(alpha: 0.11),
      onSelected: (_) => setState(() => _statusFilter = filter),
    );
  }

  @override
  Widget build(BuildContext context) => AuthGate(
    appBuilder: (isAdmin) => isAdmin
        ? _roster(context)
        : Scaffold(
            appBar: AppBar(),
            body: const Center(
              child: Text(
                'يلزم اتصال بالخادم وصلاحية إدارة نشطة لعرض القائمة.',
              ),
            ),
          ),
  );

  Widget _roster(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('إدارة المسجلين')),
      body: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
        stream: _stream,
        builder: (context, snapshot) {
          if (snapshot.hasData &&
              !serverConfirmedStaffData(
                fromCache: snapshot.data!.metadata.isFromCache,
                pendingWrites: snapshot.data!.metadata.hasPendingWrites,
              )) {
            return const Center(
              child: Text('يلزم اتصال بالخادم لعرض بيانات المشاركين.'),
            );
          }
          final registrations = snapshot.data?.docs.toList() ?? [];
          registrations.sort((a, b) {
            final aTime = a.data()['createdAt'];
            final bTime = b.data()['createdAt'];
            final aMillis = aTime is Timestamp
                ? aTime.millisecondsSinceEpoch
                : 0;
            final bMillis = bTime is Timestamp
                ? bTime.millisecondsSinceEpoch
                : 0;
            return bMillis.compareTo(aMillis);
          });
          int count(String status) => registrations
              .where((doc) => doc.data()['status'] == status)
              .length;
          final visibleRegistrations = _statusFilter == 'all'
              ? registrations
              : registrations
                    .where((doc) => doc.data()['status'] == _statusFilter)
                    .toList();
          final isDark = Theme.of(context).brightness == Brightness.dark;
          return Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(18, 16, 18, 28),
                children: [
                  Text(
                    widget.course.title,
                    style: TextStyle(
                      fontSize: 21,
                      height: 1.3,
                      fontWeight: FontWeight.w700,
                      color: scheme.onSurface,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'عدد الطلبات: ${registrations.length}  ·  '
                    'المقبولون: ${count('accepted')}  ·  '
                    'المرفوضون: ${count('rejected')}',
                    style: TextStyle(color: scheme.onSurfaceVariant),
                  ),
                  const SizedBox(height: 16),
                  // Everyone with admin permissions sees the same records
                  // from Firestore, independently of which admin added them.
                  if (snapshot.hasData && !snapshot.hasError) ...[
                    Wrap(
                      spacing: 7,
                      runSpacing: 7,
                      children: [
                        _filterChip('all', 'الكل', registrations.length),
                        _filterChip('accepted', 'المقبولون', count('accepted')),
                        _filterChip(
                          'pending',
                          'قيد الانتظار',
                          count('pending'),
                        ),
                        _filterChip('rejected', 'المرفوضون', count('rejected')),
                      ],
                    ),
                    const SizedBox(height: 18),
                  ],
                  if (snapshot.hasError)
                    const Center(child: Text('تعذر تحميل قائمة المسجلين'))
                  else if (!snapshot.hasData)
                    const Center(child: CircularProgressIndicator())
                  else if (visibleRegistrations.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 40),
                      child: Center(
                        child: Text(
                          registrations.isEmpty
                              ? 'لا توجد تسجيلات لهذه الدورة'
                              : 'لا توجد تسجيلات في هذا القسم',
                          style: TextStyle(color: scheme.onSurfaceVariant),
                        ),
                      ),
                    )
                  else
                    ...visibleRegistrations.map((doc) {
                      final data = doc.data();
                      final name = (data['fullName'] ?? '').toString();
                      final phone = (data['phone'] ?? '').toString();
                      final status = (data['status'] ?? 'pending').toString();
                      final notificationState =
                          (data['notificationState'] ?? '').toString();
                      final manual = data['source'] == 'admin';
                      final busy = _busyId == doc.id;
                      final statusColor = status == 'accepted'
                          ? CourseStatusBadge.accepted(context)
                          : status == 'rejected'
                          ? CourseStatusBadge.rejected(context)
                          : CourseStatusBadge.pending(context);
                      return Container(
                        margin: const EdgeInsets.only(bottom: 12),
                        decoration: BoxDecoration(
                          color: isDark
                              ? const Color(0xFF252B27)
                              : Colors.white,
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(
                            color: isDark
                                ? const Color(0xFF404A42)
                                : const Color(0xFFE9DFC9),
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(
                                alpha: isDark ? 0.0 : 0.035,
                              ),
                              blurRadius: 15,
                              offset: const Offset(0, 5),
                            ),
                          ],
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(17),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                name,
                                style: const TextStyle(
                                  fontSize: 17,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              if (phone.isNotEmpty) ...[
                                const SizedBox(height: 5),
                                SelectableText('رقم الهاتف: $phone'),
                              ],
                              const SizedBox(height: 11),
                              Wrap(
                                spacing: 7,
                                runSpacing: 7,
                                children: [
                                  CourseStatusBadge(
                                    label: data['removed'] == true
                                        ? 'تم حذفه'
                                        : status == 'unverified'
                                        ? 'بانتظار التحقق'
                                        : status == 'withdrawn'
                                        ? 'منسحب'
                                        : status == 'accepted'
                                        ? 'تم قبول الطلب'
                                        : status == 'rejected'
                                        ? 'تم رفض الطلب'
                                        : 'بانتظار الموافقة',
                                    color: statusColor,
                                    icon: status == 'accepted'
                                        ? Icons.check_circle_outline
                                        : status == 'rejected'
                                        ? Icons.cancel_outlined
                                        : Icons.schedule_outlined,
                                  ),
                                  if (manual)
                                    CourseStatusBadge(
                                      label: 'إضافة يدوية',
                                      color: CourseStatusBadge.pending(context),
                                      icon: Icons.person_add_alt_outlined,
                                    ),
                                ],
                              ),
                              if (status != 'pending') ...[
                                const SizedBox(height: 9),
                                Text(
                                  manual &&
                                          (data['fcmToken'] == null ||
                                              data['fcmToken'] == '')
                                      ? 'أُضيف يدويًا دون إشعار تلقائي'
                                      : notificationState == 'sent'
                                      ? 'تم طلب إرسال الإشعار'
                                      : 'لم يتم تأكيد إرسال الإشعار',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                              const SizedBox(height: 13),
                              ParticipantDecisionButtons(
                                status: status,
                                removed: data['removed'] == true,
                                onDecision: _busyId == null
                                    ? (decision) =>
                                          _decide(doc.id, decision, status)
                                    : null,
                                privacy: RegistrationPrivacyActions(
                                  key: ValueKey(doc.id),
                                  course: true,
                                  parentId: widget.course.id,
                                  registrationId: doc.id,
                                  name: name,
                                  needsVerification:
                                      data['deviceKeyHash'] != null &&
                                      data['deviceVerified'] != true,
                                  withdrawn:
                                      status == 'withdrawn' ||
                                      data['removed'] == true,
                                ),
                              ),
                              if (busy)
                                const LinearProgressIndicator(minHeight: 2),
                            ],
                          ),
                        ),
                      );
                    }),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}
