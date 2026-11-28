import '../services/backend_release.dart';

import 'package:material_ui/material_ui.dart';

import '../services/registration_privacy.dart';

const guardianNotice =
    'عند التسجيل نيابةً عن شخص آخر، احصل على إذنه، '
    'وعلى إذن وليّ الأمر إذا كان المشارك قاصرًا.';

class RegistrationReference extends StatelessWidget {
  const RegistrationReference(this.inbox, {super.key});
  final Future<RegistrationInbox> inbox;

  @override
  Widget build(BuildContext context) => FutureBuilder<RegistrationInbox>(
    future: inbox,
    builder: (context, snapshot) {
      final reference = snapshot.data?.reference ?? '';
      if (reference.isEmpty) return const SizedBox.shrink();
      return SelectableText(
        'مرجع هذا الجهاز للتحقق مع الإدارة: $reference',
        style: Theme.of(context).textTheme.bodySmall,
      );
    },
  );
}

Future<String?> confirmStaffRegistrationAction(
  BuildContext context, {
  required String action,
  required String label,
  required String name,
}) async {
  var checked = false;
  var reference = '';
  final verify = action == 'verify';
  final ok = await showDialog<bool>(
    context: context,
    builder: (dialog) => StatefulBuilder(
      builder: (context, update) => AlertDialog(
        title: Text('$label — $name'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(switch (action) {
                'verify' => 'تحقق من هوية المشارك أو من صلاحية من ينوب عنه عبر وسيلة موثوقة. اطلب منه مرجع الجهاز الظاهر في «تسجيلاتي».',
                'withdraw' => 'يُلغى المقعد وتبقى بيانات التسجيل. لا تستخدم الانسحاب لتنفيذ طلب محو البيانات.',
                _ => 'تُمحى بيانات هذا التسجيل ورمز إشعاراته نهائيًا ويُحرّر المقعد. لا يمكن التراجع عن المحو.',
              }),
              if (verify)
                TextField(
                  decoration: const InputDecoration(
                    labelText: 'مرجع جهاز مقدّم الطلب',
                  ),
                  onChanged: (v) =>
                      update(() => reference = v.trim().toLowerCase()),
                ),
              CheckboxListTile(
                value: checked,
                title: const Text(
                  'تحققت من هوية مقدم الطلب وصلاحيته لهذا الإجراء.',
                ),
                onChanged: (v) => update(() => checked = v == true),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('رجوع'),
          ),
          FilledButton(
            onPressed:
                checked &&
                    (!verify || RegExp(r'^[0-9a-f]{12}$').hasMatch(reference))
                ? () => Navigator.pop(dialog, true)
                : null,
            child: Text(label),
          ),
        ],
      ),
    ),
  );
  return ok == true ? reference : null;
}

class RegistrationPrivacyActions extends StatefulWidget {
  const RegistrationPrivacyActions({
    super.key,
    required this.course,
    required this.parentId,
    required this.registrationId,
    required this.needsVerification,
    required this.withdrawn,
    this.onResend,
    required this.name,
  });
  final VoidCallback? onResend;
  final bool course;
  final String parentId;
  final String registrationId;
  final String name;
  final bool needsVerification;
  final bool withdrawn;

  @override
  State<RegistrationPrivacyActions> createState() =>
      _RegistrationPrivacyState();
}

class _RegistrationPrivacyState extends State<RegistrationPrivacyActions> {
  bool busy = false;

  Future<void> act(String action, String label) async {
    if (busy) return;
    setState(() => busy = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final prepared = await manageRegistration(
        course: widget.course,
        parentId: widget.parentId,
        registrationId: widget.registrationId,
        action: 'prepare',
      );
      if (!mounted) return;
      final reference = await confirmStaffRegistrationAction(
        context,
        action: action,
        label: label,
        name: widget.name,
      );
      if (reference == null || !mounted) return;
      await manageRegistration(
        course: widget.course,
        parentId: widget.parentId,
        registrationId: widget.registrationId,
        action: action,
        reference: reference,
        generation: prepared['generation'] as String,
        identityChecked: true,
      );
      if (messenger.mounted) {
        messenger.showSnackBar(SnackBar(content: Text('تم $label')));
      }
    } catch (_) {
      if (messenger.mounted) {
        messenger.showSnackBar(
          const SnackBar(
            content: Text(
              'تعذّر إتمام الإجراء. راجع المرجع والسعة والصلاحيات ثم حدّث القائمة.',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!upgradedFirebaseBackend && widget.onResend == null) {
      return const SizedBox.shrink();
    }
    return PopupMenuButton<String>(
      tooltip: 'الخصوصية وخيارات التسجيل',
      enabled: !busy,
      onSelected: (action) {
        if (action == 'resend') {
          widget.onResend?.call();
        } else {
          act(action, switch (action) {
            'verify' => 'تأكيد التحقق',
            'withdraw' => 'تسجيل الانسحاب',
            _ => 'محو بيانات التسجيل',
          });
        }
      },
      itemBuilder: (_) => [
        if (upgradedFirebaseBackend && widget.needsVerification)
          const PopupMenuItem(
            value: 'verify',
            child: Text('التحقق من المشارك والجهاز'),
          ),
        if (upgradedFirebaseBackend && !widget.withdrawn)
          const PopupMenuItem(value: 'withdraw', child: Text('تسجيل الانسحاب')),
        if (upgradedFirebaseBackend)
          const PopupMenuItem(
            value: 'erase',
            child: Text('محو بيانات التسجيل'),
          ),
        if (widget.onResend != null)
          const PopupMenuItem(
            value: 'resend',
            child: Text('إعادة إرسال الإشعار'),
          ),
      ],
    );
  }
}

class ParticipantDecisionButtons extends StatelessWidget {
  const ParticipantDecisionButtons({
    super.key,
    required this.status,
    required this.removed,
    required this.onDecision,
    required this.privacy,
  });
  final String status;
  final bool removed;
  final ValueChanged<String>? onDecision;
  final Widget privacy;
  @override
  Widget build(BuildContext context) => Wrap(
    spacing: 8,
    runSpacing: 8,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      if (!removed &&
          (status == 'pending' ||
              (!upgradedFirebaseBackend && status == 'rejected')))
        FilledButton.icon(
          onPressed: onDecision == null ? null : () => onDecision!('accepted'),
          icon: const Icon(Icons.check),
          label: const Text('قبول'),
        ),
      if (!removed &&
          (status == 'pending' ||
              (!upgradedFirebaseBackend && status == 'accepted')))
        OutlinedButton.icon(
          onPressed: onDecision == null ? null : () => onDecision!('rejected'),
          icon: const Icon(Icons.close),
          label: const Text('رفض'),
        ),
      if (upgradedFirebaseBackend &&
          !removed &&
          ['pending', 'accepted', 'rejected', 'unverified'].contains(status))
        OutlinedButton.icon(
          onPressed: onDecision == null ? null : () => onDecision!('remove'),
          icon: const Icon(Icons.person_remove_outlined),
          label: const Text('حذف'),
        ),
      privacy,
    ],
  );
}
