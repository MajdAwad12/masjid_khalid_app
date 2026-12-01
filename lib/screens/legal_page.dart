import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:url_launcher/url_launcher.dart';

import '../privacy_notice_ar.dart';

class LegalPage extends StatefulWidget {
  const LegalPage({
    super.key,
    required this.privacy,
    this.webUrl = '',
  });

  final bool privacy;
  final String webUrl;

  @override
  State<LegalPage> createState() => _LegalPageState();
}

class _LegalPageState extends State<LegalPage> {
  late final copy = Future.value(
    (widget.privacy ? privacyNoticeAr : termsNoticeAr).trim(),
  );

  @override
  Widget build(BuildContext context) {
    final url = Uri.tryParse(widget.webUrl);
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.privacy ? 'سياسة الخصوصية' : 'شروط الاستخدام'),
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            FutureBuilder<String>(
              future: copy,
              builder: (_, snapshot) => SelectableText(
                snapshot.data ?? (snapshot.hasError ? 'تعذر عرض النص.' : ''),
                style: const TextStyle(height: 1.65),
              ),
            ),
            TextButton(
              onPressed: () async {
                try {
                  if (await launchUrl(
                    Uri(scheme: 'mailto', path: publicSupportMailbox),
                    mode: LaunchMode.externalApplication,
                  )) {
                    return;
                  }
                } catch (_) {
                  // Offer a copy action when no email app is available.
                }
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: const Text('تعذر فتح تطبيق البريد'),
                      action: SnackBarAction(
                        label: 'نسخ البريد',
                        onPressed: () => Clipboard.setData(
                          const ClipboardData(text: publicSupportMailbox),
                        ),
                      ),
                    ),
                  );
                }
              },
              child: const Text(publicSupportMailbox, textDirection: TextDirection.ltr),
            ),
            if (url != null && url.isScheme('https') && url.host.isNotEmpty)
              TextButton.icon(
                icon: const Icon(Icons.open_in_new),
                label: const Text('عرض السياسة على الموقع'),
                onPressed: () async {
                  try {
                    if (await launchUrl(
                      url,
                      mode: LaunchMode.externalApplication,
                    )) {
                      return;
                    }
                  } catch (_) {
                    // The full policy remains available offline.
                  }
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('تعذر فتح الموقع')),
                    );
                  }
                },
              ),
          ],
        ),
      ),
    );
  }
}
