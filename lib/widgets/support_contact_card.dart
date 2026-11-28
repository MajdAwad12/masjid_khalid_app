import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:material_ui/material_ui.dart';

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
  const SupportContactCard({
    super.key,
    required this.isAdmin,
    required this.fallbackName,
    required this.fallbackPhone,
    this.firestore,
  });
  final bool isAdmin;
  final String fallbackName, fallbackPhone;
  final FirebaseFirestore? firestore;
  @override
  State<SupportContactCard> createState() => _SupportContactCardState();
}

class _SupportContactCardState extends State<SupportContactCard> {
  late final ref = (widget.firestore ?? FirebaseFirestore.instance).doc(
    'app_settings/support',
  );
  late var updates = ref.snapshots(includeMetadataChanges: true);
  @override
  Widget build(
    BuildContext context,
  ) => StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
    stream: updates,
    builder: (context, snapshot) {
      final data = snapshot.data?.data();
      final storedName = data?['name'];
      final storedPhone = data?['phone'];
      final name = storedName is String ? storedName : widget.fallbackName;
      final phone = storedPhone is String ? storedPhone : widget.fallbackPhone;
      // A server snapshot also confirms access when the document is absent.
      final canEdit =
          widget.isAdmin && snapshot.data?.metadata.isFromCache == false;
      final denied =
          snapshot.error is FirebaseException &&
          (snapshot.error as FirebaseException).code == 'permission-denied';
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
              const SizedBox(height: 14),
              Text(
                'اسم المسؤول: $name',
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 7),
              Text('رقم الهاتف: \u2066$phone\u2069'),
              if (snapshot.connectionState == ConnectionState.waiting)
                const LinearProgressIndicator(),
              if (snapshot.hasError && !denied)
                const Text('تعذر تحديث بيانات التواصل.'),
              if (snapshot.hasError && (widget.isAdmin || !denied))
                TextButton(
                  onPressed: () => setState(() {
                    updates = ref.snapshots(includeMetadataChanges: true);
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
                        name: name == 'يُضاف اسم المسؤول لاحقًا' ? '' : name,
                        phone:
                            RegExp(r'^\+?[0-9]{7,15}$')
                                .hasMatch(normalizedSupportPhone(phone))
                            ? phone
                            : '',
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
      await widget.save(name.trim(), normalizedSupportPhone(phone));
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
                    if (trimmed.isEmpty) return 'أدخل اسم المسؤول';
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
