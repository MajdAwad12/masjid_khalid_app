import '../widgets/support_contact_card.dart';

import 'package:material_ui/material_ui.dart';

import 'legal_page.dart';

import '../auth/auth_service.dart';
import '../services/theme_controller.dart';
import '../widgets/masjid_section_style.dart';
import '../widgets/public_notifications_settings_card.dart';
import 'admin_login_dialog.dart';
import 'admins_management_page.dart';
import 'system_management_page.dart';

Future<void> _signOut(BuildContext context) async {
  try {
    await AuthService.signOut();
    if (context.mounted) {
      Navigator.of(context).popUntil((route) => route.isFirst);
    }
  } catch (_) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('تعذر تسجيل الخروج، حاول مرة أخرى')),
      );
    }
  }
}

// Settings for every visitor, with additional controls for authenticated admins.
class AccountSettingsPage extends StatelessWidget {
  final bool isAdmin;
  final String managerName;
  final String managerPhone;
  final String privacyUrl;

  const AccountSettingsPage({
    super.key,
    required this.isAdmin,
    required this.managerName,
    required this.managerPhone,
    this.privacyUrl = '',
  });

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(18, 18, 18, 16),
                children: [
                  SettingsHeader(isAdmin: isAdmin),
                  const SizedBox(height: 26),
                  const _SettingsHeading(
                    'الدعم والمساعدة',
                    Icons.support_agent_outlined,
                  ),
                  const SizedBox(height: 10),
                  SupportContactCard(
                    isAdmin: isAdmin,
                    fallbackName: managerName,
                    fallbackPhone: managerPhone,
                  ),
                  for (final privacy in [true, false]) ...[
                    const SizedBox(height: 12),
                    MosqueCardShell(
                      accent: MosquePalette.amber,
                      child: ListTile(
                        leading: Icon(
                          privacy
                              ? Icons.privacy_tip_outlined
                              : Icons.description_outlined,
                        ),
                        title: Text(
                          privacy ? 'سياسة الخصوصية' : 'شروط الاستخدام',
                        ),
                        trailing: const Icon(Icons.chevron_left),
                        onTap: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => LegalPage(
                              privacy: privacy,
                              contact: '$managerName · $managerPhone',
                              webUrl: privacy ? privacyUrl : '',
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                  if (isAdmin) ...[
                    const SizedBox(height: 12),
                    MosqueCardShell(
                      accent: MosquePalette.amber,
                      child: ListTile(
                        leading: const Icon(Icons.settings_outlined),
                        title: const Text('إدارة النظام'),
                        trailing: const Icon(Icons.chevron_left),
                        onTap: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => const SystemManagementPage(),
                          ),
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: 24),
                  const _SettingsHeading(
                    'الإشعارات',
                    Icons.notifications_active_outlined,
                  ),
                  const SizedBox(height: 10),
                  const PublicNotificationsSettingsCard(),
                ],
              ),
            ),
            if (isAdmin)
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 8, 18, 12),
                child: OutlinedButton.icon(
                  icon: const Icon(Icons.logout_rounded),
                  label: const Text('تسجيل الخروج'),
                  onPressed: () => _signOut(context),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Theme.of(context).colorScheme.error,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class SettingsHeader extends StatelessWidget {
  const SettingsHeader({super.key, required this.isAdmin});
  final bool isAdmin;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          textDirection: TextDirection.ltr,
          children: [
            IconButton(
              tooltip: isAdmin ? 'إدارة المسؤولين' : 'دخول المسؤول',
              icon: const Icon(Icons.account_circle_outlined),
              onPressed: () {
                if (isAdmin) {
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const AdminsManagementPage(),
                    ),
                  );
                } else {
                  showDialog<bool>(
                    context: context,
                    builder: (_) => const AdminLoginDialog(),
                  );
                }
              },
            ),
            Expanded(
              child: Text(
                '⚙️ الإعدادات',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.headlineSmall
                    ?.copyWith(fontWeight: FontWeight.bold),
              ),
            ),
            IconButton(
              tooltip: dark ? 'تفعيل الوضع النهاري' : 'تفعيل الوضع الليلي',
              icon: Icon(
                dark ? Icons.dark_mode_outlined : Icons.light_mode_outlined,
              ),
              onPressed: () => themeController.setDarkMode(!dark),
            ),
          ],
        ),
      ],
    );
  }
}

class _SettingsHeading extends StatelessWidget {
  final String title;
  final IconData icon;
  const _SettingsHeading(this.title, this.icon);

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(icon, size: 18, color: MosquePalette.amber),
        const SizedBox(width: 9),
        Text(
          title,
          style: Theme.of(context).textTheme.titleMedium
              ?.copyWith(fontWeight: FontWeight.w700),
        ),
      ],
    );
  }
}
