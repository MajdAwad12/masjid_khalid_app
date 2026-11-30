import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:material_ui/material_ui.dart';

import '../auth/auth_gate.dart';
import '../services/backend_release.dart';
import 'course_status_badge.dart';
import 'registration_guardian_notice.dart';
import 'support_contact_card.dart' show normalizedSupportPhone;

class RegistrationRoster extends StatefulWidget {
  const RegistrationRoster({
    super.key,
    required this.title,
    required this.stream,
    required this.addParticipant,
    required this.decide,
    required this.errorMessage,
  });

  final String title;
  final Stream<QuerySnapshot<Map<String, dynamic>>> stream;
  final Future<void> Function(String name, String phone) addParticipant;
  final Future<bool> Function(String id, String decision, String expectedStatus)
  decide;
  final String Function(Object) errorMessage;

  @override
  State<RegistrationRoster> createState() => _RegistrationRosterState();
}

class _RegistrationRosterState extends State<RegistrationRoster> {
  String? _busyId;

  void _notice(String text) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
    }
  }

  Future<void> _decide(
    String id,
    String decision,
    String expectedStatus,
  ) async {
    if (_busyId != null) return;
    final label = decision == 'accepted' ? 'قبول' : 'رفض';
    final changingExisting = expectedStatus != 'pending';
    final previousLabel = expectedStatus == 'accepted'
        ? 'مقبول'
        : expectedStatus == 'rejected'
        ? 'مرفوض'
        : 'قيد الانتظار';
    final nextLabel = decision == 'accepted' ? 'مقبول' : 'مرفوض';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(decision == 'remove' ? 'حذف التسجيل' : changingExisting ? 'تعديل قرار التسجيل' : '$label التسجيل'),
        content: Text(
          decision == 'remove' ? 'هل تريد حذف تسجيل هذا المشارك نهائيًا؟' : changingExisting
              ? 'هل تريد تغيير حالة هذا المشارك من $previousLabel إلى $nextLabel؟'
              : 'هل تريد تأكيد القرار؟',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('تأكيد'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted || _busyId != null) return;
    setState(() => _busyId = id);
    try {
      // The server checks expectedStatus atomically. Never send a hard-coded
      // "pending" when correcting an earlier acceptance or rejection.
      final notified = await widget.decide(id, decision, expectedStatus);
      _notice(
        decision == 'remove' ? 'تم حذف التسجيل.' : notified
            ? 'تم حفظ القرار وإرسال الإشعار'
            : 'تم حفظ القرار، ولم يتم تأكيد إرسال الإشعار.',
      );
    } catch (error) {
      _notice(widget.errorMessage(error));
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Future<void> _add() async {
    final entry = await showDialog<(String, String)>(
      context: context,
      builder: (_) => const _ManualEntryDialog(),
    );
    if (entry == null || !mounted || _busyId != null) return;
    setState(() => _busyId = '');
    try {
      await widget.addParticipant(entry.$1, entry.$2);
      _notice('تمت إضافة المشارك بنجاح');
    } catch (error) {
      _notice(widget.errorMessage(error));
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('إدارة المسجلين')),
    body: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: widget.stream,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return const Center(child: Text('تعذر تحميل قائمة المسجلين'));
        }
        final data = snapshot.data;
        if (data == null) {
          return const Center(child: CircularProgressIndicator());
        }
        if (!serverConfirmedStaffData(
          fromCache: data.metadata.isFromCache,
          pendingWrites: data.metadata.hasPendingWrites,
        )) {
          return const Center(
            child: Text('يلزم اتصال بالخادم لعرض بيانات المشاركين.'),
          );
        }

        int createdAt(QueryDocumentSnapshot<Map<String, dynamic>> doc) {
          final time = doc.data()['createdAt'];
          return time is Timestamp ? time.millisecondsSinceEpoch : 0;
        }

        final docs = [...data.docs]
          ..sort((a, b) => createdAt(b).compareTo(createdAt(a)));
        int count(String status) =>
            docs.where((d) => d.data()['status'] == status).length;
        final backendReady = upgradedFirebaseBackend;
        final canAdd = _busyId == null && backendReady;
        return Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: ListView(
              padding: const EdgeInsets.all(18),
              children: [
                Text(
                  widget.title,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: 8),
                Text(
                  'عدد الطلبات: ${docs.length}  ·  قيد الانتظار: ${count('pending')}  ·  المقبولون: ${count('accepted')}  ·  المرفوضون: ${count('rejected')}',
                ),
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: canAdd ? _add : null,
                  icon: const Icon(Icons.person_add_alt_1_outlined),
                  label: const Text('إضافة يدوية'),
                ),
                if (!backendReady)
                  const Padding(
                    padding: EdgeInsets.only(top: 8),
                    child: Text(
                      'قرارات التسجيل متوقفة حتى يتم تفعيل إصدار Firebase المحدّث في هذه البيئة.',
                    ),
                  ),
                const SizedBox(height: 12),
                if (docs.isEmpty)
                  const Center(child: Text('لا توجد تسجيلات لهذا البرنامج')),
                for (final doc in docs)
                  _ParticipantCard(
                    key: ValueKey(doc.id),
                    data: doc.data(),
                    busy: _busyId == doc.id,
                    operationBusy: _busyId != null,
                    backendReady: backendReady,
                    onDecision: (decision, expectedStatus) =>
                        _decide(doc.id, decision, expectedStatus),
                    onUnavailable: _notice,
                  ),
              ],
            ),
          ),
        );
      },
    ),
  );
}

class _ParticipantCard extends StatelessWidget {
  const _ParticipantCard({
    super.key,
    required this.data,
    required this.busy,
    required this.operationBusy,
    required this.backendReady,
    required this.onDecision,
    required this.onUnavailable,
  });

  final Map<String, dynamic> data;
  final bool busy;
  final bool operationBusy;
  final bool backendReady;
  final void Function(String decision, String expectedStatus) onDecision;
  final ValueChanged<String> onUnavailable;

  void _handleDecision(String decision, String status, bool removed) {
    if (operationBusy) return;
    if (removed) {
      onUnavailable('هذا التسجيل محذوف ولا يمكن اتخاذ قرار بشأنه.');
      return;
    }
    if (!const ['pending', 'accepted', 'rejected'].contains(status)) {
      onUnavailable('لا يمكن اتخاذ قرار بشأن تسجيل بهذه الحالة.');
      return;
    }
    if (status == decision) {
      onUnavailable(
        decision == 'accepted'
            ? 'هذا المشارك مقبول بالفعل.'
            : 'هذا المشارك مرفوض بالفعل.',
      );
      return;
    }
    if (!backendReady) {
      onUnavailable(
        'خدمة قرارات التسجيل غير مفعّلة في بيئة Firebase الحالية. '
        'تحقق من ربط التطبيق ببيئة الاختبار أو نشر الخادم المحدّث.',
      );
      return;
    }
    onDecision(decision, status);
  }

  @override
  Widget build(BuildContext context) {
    final status = (data['status'] ?? '').toString();
    final removed = data['removed'] == true;
    final label = removed
        ? 'تم حذفه'
        : switch (status) {
            'pending' => 'بانتظار الموافقة',
            'accepted' => 'تم قبول الطلب',
            'rejected' => 'تم رفض الطلب',
            'withdrawn' => 'منسحب',
            'cancelled' || 'canceled' => 'تم إلغاء التسجيل',
            _ => 'حالة غير معروفة',
          };

    final green = CourseStatusBadge.accepted(context);
    final red = CourseStatusBadge.rejected(context);
    final statusColor = !removed && status == 'accepted'
        ? green
        : !removed && status == 'rejected'
        ? red
        : CourseStatusBadge.pending(context);
    final phone = (data['phone'] ?? '').toString();
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final scheme = Theme.of(context).colorScheme;
    const softGreen = Color(0xFF4E866B);
    const softRed = Color(0xFFB16A70);
    final canChange = !removed &&
        const ['pending', 'accepted', 'rejected'].contains(status);

    Widget decisionButton(String decision, String text, Color color) {
      final selected = !removed && status == decision;
      final canSubmit = canChange &&
          status != decision && backendReady && !operationBusy;
      // Both actions stay visible. A completed decision can be corrected
      // unless the registration is withdrawn or removed.
      final foreground = color.withValues(
        alpha: selected || canSubmit ? 1 : 0.72,
      );
      return SizedBox(
        width: 90,
        child: OutlinedButton(
          onPressed: operationBusy
              ? null
              : () => _handleDecision(decision, status, removed),
          style: OutlinedButton.styleFrom(
            foregroundColor: foreground,
            backgroundColor: color.withValues(
              alpha: isDark ? (selected ? 0.22 : 0.13) : (selected ? 0.16 : 0.075),
            ),
            disabledForegroundColor: foreground.withValues(alpha: 0.55),
            disabledBackgroundColor: color.withValues(alpha: isDark ? 0.12 : 0.06),
            side: BorderSide(
              color: color.withValues(alpha: selected ? 0.42 : 0.20),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            minimumSize: const Size(90, 38),
            tapTargetSize: MaterialTapTargetSize.padded,
            visualDensity: VisualDensity.compact,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
            ),
            textStyle: const TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
            ),
          ),
          child: Text(text),
        ),
      );
    }

    return Card(
      color: isDark ? scheme.surface : Colors.white,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      margin: const EdgeInsets.only(bottom: 10),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: isDark
              ? scheme.outlineVariant.withValues(alpha: 0.45)
              : const Color(0xFFE7E9E8),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              Expanded(child: Text(
                (data['fullName'] ?? '').toString(),
                style: Theme.of(context).textTheme.titleMedium,
              )),
              IconButton(
                tooltip: 'حذف',
                icon: const Icon(Icons.delete_outline),
                onPressed: backendReady && !operationBusy
                    ? () => onDecision('remove', status) : null,
              ),
            ]),
            const SizedBox(height: 3),
            Text('رقم الهاتف: ${phone.isEmpty ? 'غير متوفر' : phone}'),
            const SizedBox(height: 9),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                CourseStatusBadge(label: label, color: statusColor),
                if (data['source'] == 'admin')
                  CourseStatusBadge(
                    label: 'إضافة يدوية',
                    color: CourseStatusBadge.pending(context),
                  ),
              ],
            ),
            const SizedBox(height: 11),
            Row(
              textDirection: TextDirection.rtl,
              mainAxisAlignment: MainAxisAlignment.start,
              children: [
                decisionButton('accepted', 'قبول', softGreen),
                const Flexible(child: SizedBox(width: 150)),
                decisionButton('rejected', 'رفض', softRed),
              ],
            ),
            if (busy) ...[
              const SizedBox(height: 5),
              const LinearProgressIndicator(minHeight: 2),
            ],
          ],
        ),
      ),
    );
  }
}

class _ManualEntryDialog extends StatefulWidget {
  const _ManualEntryDialog();
  @override
  State<_ManualEntryDialog> createState() => _ManualEntryDialogState();
}

class _ManualEntryDialogState extends State<_ManualEntryDialog> {
  final _form = GlobalKey<FormState>();
  var _name = '';
  var _phone = '';

  void _submit() {
    if (_form.currentState!.validate()) {
      Navigator.pop(context, (
        _name.trim(),
        normalizedSupportPhone(_phone.trim()),
      ));
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('إضافة يدوية'),
    content: SingleChildScrollView(
      child: Form(
        key: _form,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(guardianNotice),
            TextFormField(
              maxLength: 80,
              decoration: const InputDecoration(labelText: 'الاسم الكامل'),
              onChanged: (v) => _name = v,
              validator: (v) =>
                  (v ?? '').trim().isEmpty ? 'أدخل اسم المشارك' : null,
            ),
            TextFormField(
              maxLength: 32,
              keyboardType: TextInputType.phone,
              decoration: const InputDecoration(
                labelText: 'رقم الهاتف (اختياري)',
              ),
              onChanged: (v) => _phone = v,
              validator: (v) {
                final raw = (v ?? '').trim();
                if (raw.isEmpty ||
                    RegExp(r'^\+?\d{8,15}$')
                        .hasMatch(normalizedSupportPhone(raw))) {
                  return null;
                }
                return 'أدخل رقم هاتف صحيحًا';
              },
            ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('إلغاء'),
      ),
      FilledButton(onPressed: _submit, child: const Text('إضافة')),
    ],
  );
}

