import 'package:material_ui/material_ui.dart';

import '../auth/auth_gate.dart';
import '../widgets/admin_recovery_email_card.dart';
import '../services/backend_release.dart';
import 'registration_privacy_page.dart';
import 'change_admin_password_dialog.dart';
import 'delete_account_dialog.dart';

class SystemManagementPage extends StatelessWidget {
  const SystemManagementPage({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('إدارة النظام')),
    body: AuthGate(
      appBuilder: (isAdmin) => SystemManagementBody(isAdmin: isAdmin),
    ),
  );
}

class SystemManagementBody extends StatelessWidget {
  const SystemManagementBody({super.key, required this.isAdmin});

  final bool isAdmin;

  Future<void> _changePassword(BuildContext context) async {
    final updated = await showDialog<bool>(
      context: context,
      builder: (_) => const ChangeAdminPasswordDialog(),
    );
    if (updated == true && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('تم تغيير كلمة المرور بنجاح')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!isAdmin) {
      return const Center(
        child: Text('يتطلب عرض هذه الصفحة صلاحية مسؤول نشطة.'),
      );
    }
    final errorColor = Theme.of(context).colorScheme.error;
    return SafeArea(
      top: false,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 650),
          child: ListView(
            padding: const EdgeInsets.all(20),
            children: [
              Card(
                child: ListTile(
                  leading: const Icon(Icons.lock_outline),
                  title: const Text('تغيير كلمة المرور'),
                  onTap: () => _changePassword(context),
                ),
              ),
              const SizedBox(height: 12),
              if (upgradedFirebaseBackend) ...[
                Card(
                  child: ListTile(
                    leading: const Icon(Icons.privacy_tip_outlined),
                    title: const Text('خصوصية التسجيلات'),
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute<void>(
                        builder: (_) => const RegistrationPrivacyPage(),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
              ],
              const AdminRecoveryEmailCard(),
              const SizedBox(height: 12),
              Card(
                child: ListTile(
                  leading: Icon(Icons.delete_outline, color: errorColor),
                  title: Text(
                    'حذف حسابي نهائيًا',
                    style: TextStyle(color: errorColor),
                  ),
                  onTap: () => showDialog<void>(
                    context: context,
                    barrierDismissible: false,
                    builder: (_) => const DeleteAccountDialog(),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
