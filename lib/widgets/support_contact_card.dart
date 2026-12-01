import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'masjid_section_style.dart';

String normalizedSupportPhone(String value) {
  return value
      .replaceAllMapped(RegExp('[٠-٩۰-۹]'), (m) {
        final code = m[0]!.codeUnitAt(0);
        return (code >= 0x6f0 ? code - 0x6f0 : code - 0x660).toString();
      })
      .replaceAll(RegExp(r'[ ()-]'), '');
}

class SupportContactCard extends StatefulWidget {
  const SupportContactCard({super.key, required this.isAdmin, this.firestore});
  final bool isAdmin;
  final FirebaseFirestore? firestore;
  @override
  State<SupportContactCard> createState() => _SupportContactCardState();
}

class _SupportContactCardState extends State<SupportContactCard> {
  late final ref = (widget.firestore ?? FirebaseFirestore.instance).doc(
    'app_settings/support',
  );
  late var updates = _publicUpdates();

  // An upgraded installation can still have a retired contact in Firestore's
  // offline cache. Trust that cache again after its first server refresh.
  static const _refreshedKey = 'public_support_refreshed_v1';
  bool refreshed = false;

  Stream<DocumentSnapshot<Map<String, dynamic>>?> _publicUpdates() {
    return ref.snapshots(includeMetadataChanges: true).asyncMap((doc) async {
      if (doc.metadata.hasPendingWrites) return null;
      if (!refreshed) {
        final fromServer = !doc.metadata.isFromCache;
        try {
          final prefs = await SharedPreferences.getInstance();
          if (fromServer) {
            await prefs.setBool(_refreshedKey, true);
          }
          refreshed = fromServer || prefs.getBool(_refreshedKey) == true;
        } catch (_) {
          refreshed = fromServer;
        }
      }
      return refreshed ? doc : null;
    });
  }
  @override
  Widget build(
    BuildContext context,
  ) => StreamBuilder<DocumentSnapshot<Map<String, dynamic>>?>(
    stream: updates,
    builder: (context, snapshot) {
      final data = snapshot.data?.data();
      final storedName = data?['name'];
      final storedPhone = data?['phone'];
      final name = storedName is String ? storedName.trim() : '';
      final phone = storedPhone is String ? storedPhone.trim() : '';
      // A server snapshot also confirms access when the document is absent.
      final canEdit =
          widget.isAdmin && snapshot.data?.metadata.isFromCache == false;
      final denied =
          snapshot.error is FirebaseException &&
          (snapshot.error as FirebaseException).code == 'permission-denied';
      if (!widget.isAdmin &&
          name.isEmpty &&
          phone.isEmpty &&
          (!snapshot.hasError || denied)) {
        return const SizedBox.shrink();
      }
      return MosqueCardShell(
        accent: MosquePalette.amber,
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'لأي استفسار أو مشكلة تقنية، يمكنك التواصل مع مسؤول المسجد.',
              ),
              if (name.isNotEmpty || phone.isNotEmpty)
                const SizedBox(height: 14),
              if (name.isNotEmpty)
                Text(
                  'اسم المسؤول: $name',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              if (name.isNotEmpty && phone.isNotEmpty)
                const SizedBox(height: 7),
              if (phone.isNotEmpty) Text('رقم الهاتف: \u2066$phone\u2069'),
              if (snapshot.connectionState == ConnectionState.waiting)
                const LinearProgressIndicator(),
              if (snapshot.hasError && !denied)
                const Text('تعذر تحديث بيانات التواصل.'),
              if (snapshot.hasError && (widget.isAdmin || !denied))
                TextButton(
                  onPressed: () => setState(() {
                    updates = _publicUpdates();
                  }),
                  child: const Text('إعادة المحاولة'),
                ),
              if (canEdit)
                TextButton.icon(
                  icon: const Icon(Icons.edit_outlined),
                  label: const Text('تعديل'),
                  onPressed: () async {
                    final saved = await showDialog<bool>(
                      context: context,
                      barrierDismissible: false,
                      builder: (_) => SupportContactEditor(
                        name: name,
                        phone: phone,
                        save: (name, phone) =>
                            ref.firestore.runTransaction((tx) async {
                              final current = (await tx.get(ref)).data();
                              if (current?['name'] != data?['name'] ||
                                  current?['phone'] != data?['phone']) {
                                throw StateError('support-contact-changed');
                              }
                              tx.set(ref, {'name': name, 'phone': phone});
                            }),
                      ),
                    );
                    if (saved == true && context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('تم تحديث بيانات التواصل'),
                        ),
                      );
                    }
                  },
                ),
            ],
          ),
        ),
      );
    },
  );
}

class SupportContactEditor extends StatefulWidget {
  const SupportContactEditor({
    super.key,
    required this.name,
    required this.phone,
    required this.save,
  });
  final String name, phone;
  final Future<void> Function(String, String) save;
  @override
  State<SupportContactEditor> createState() => _SupportContactEditorState();
}

class _SupportContactEditorState extends State<SupportContactEditor> {
  final form = GlobalKey<FormState>();
  late String name = widget.name, phone = widget.phone;
  bool saving = false;
  String? errorMessage;
  Future<void> submit() async {
    if (!form.currentState!.validate() || saving) return;
    setState(() {
      saving = true;
      errorMessage = null;
    });
    try {
      await widget.save(name.trim(), normalizedSupportPhone(phone.trim()));
      if (mounted) Navigator.pop(context, true);
    } catch (error) {
      if (mounted) {
        setState(() {
          saving = false;
          errorMessage = switch (error) {
            FirebaseException(code: 'permission-denied') =>
              'تعذر الحفظ. لا تملك صلاحية تعديل بيانات التواصل.',
            StateError(message: 'support-contact-changed') =>
              'تغيرت بيانات التواصل. أعد فتح التعديل لعرض أحدث البيانات.',
            _ => 'تعذر الحفظ. تحقق من الاتصال ثم حاول مجددًا.',
          };
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !saving,
    child: Directionality(
      textDirection: TextDirection.rtl,
      child: AlertDialog(
        title: const Text('تعديل بيانات التواصل'),
        content: SingleChildScrollView(
          child: Form(
            key: form,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextFormField(
                  initialValue: widget.name,
                  maxLength: 80,
                  enabled: !saving,
                  decoration: const InputDecoration(labelText: 'اسم المسؤول'),
                  validator: (value) {
                    final trimmed = (value ?? '').trim();
                    if (trimmed.runes.length > 80 ||
                        RegExp(r'[\p{C}]', unicode: true).hasMatch(trimmed)) {
                      return 'أدخل اسمًا صالحًا بحد أقصى ٨٠ حرفًا';
                    }
                    return null;
                  },
                  onChanged: (v) => name = v,
                ),
                TextFormField(
                  initialValue: widget.phone,
                  enabled: !saving,
                  textDirection: TextDirection.ltr,
                  keyboardType: TextInputType.phone,
                  decoration: const InputDecoration(labelText: 'رقم الهاتف'),
                  validator: (v) =>
                      (v ?? '').trim().isEmpty ||
                          RegExp(r'^\+?[0-9]{7,15}$')
                              .hasMatch(normalizedSupportPhone(v ?? ''))
                      ? null
                      : 'أدخل رقم هاتف صحيحًا',
                  onChanged: (v) => phone = v,
                ),
                if (errorMessage != null) Text(errorMessage!),
                if (saving) const LinearProgressIndicator(),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: saving ? null : () => Navigator.pop(context),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: saving ? null : submit,
            child: const Text('حفظ'),
          ),
        ],
      ),
    ),
  );
}
