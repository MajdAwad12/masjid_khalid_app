import '../widgets/notification_title_review.dart';
import '../services/backend_release.dart';
import '../services/public_installation.dart';

import 'package:url_launcher/url_launcher.dart';

import 'package:cloud_functions/cloud_functions.dart';

import '../widgets/masjid_media.dart';
import '../widgets/announcement_link_text.dart';

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../widgets/masjid_section_style.dart';

// Colors used by the existing mosque application.
class AnnouncementColors {
  static const dividerGold = Color(0xFFFFC107);
  static const gold = Color(0xFFA16602);
  static const dark = Color(0xFF342F27);
  static const muted = Color(0xFF756C5D);
  static const border = Color(0xFFE9DFC9);
  static const paleGold = Color(0xFFF9EED7);
}

// Keeps the original API used by main.dart.
class AnnouncementsPage extends StatefulWidget {
  final bool isAdmin;

  const AnnouncementsPage({
    super.key,
    this.isAdmin = false,
    this.publishedStream,
    this.hiddenStream,
  });

  final Stream<QuerySnapshot<Map<String, dynamic>>>? publishedStream;
  final Stream<QuerySnapshot<Map<String, dynamic>>>? hiddenStream;

  @override
  State<AnnouncementsPage> createState() => _AnnouncementsPageState();
}

class _AnnouncementsPageState extends State<AnnouncementsPage> {
  late final Stream<QuerySnapshot<Map<String, dynamic>>> _announcementsStream;
  late final hiddenStream =
      widget.hiddenStream ??
      FirebaseFirestore.instance
          .collection('hidden_announcements')
          .snapshots(includeMetadataChanges: true);
  String? _deletingId;

  @override
  void initState() {
    super.initState();
    _announcementsStream =
        widget.publishedStream ??
        _publishedQuery().snapshots(includeMetadataChanges: true);
  }

  Query<Map<String, dynamic>> _publishedQuery() {
    final public = FirebaseFirestore.instance.collection('announcements');
    return upgradedFirebaseBackend && widget.isAdmin
        ? public
        : public.orderBy('publishedAt', descending: true);
  }

  void _showNotice(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _openEditor({
    DocumentSnapshot<Map<String, dynamic>>? document,
  }) async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AnnouncementEditorDialog(document: document),
    );
    if (!mounted || saved != true) return;
    _showNotice(
      document == null ? 'تم حفظ الإعلان بنجاح' : 'تم تعديل الإعلان بنجاح',
    );
  }

  Future<void> _deleteAnnouncement(
    DocumentSnapshot<Map<String, dynamic>> document,
  ) async {
    if (_deletingId != null) return;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('حذف الإعلان'),
        content: const Text('هل أنت متأكد من حذف هذا الإعلان نهائيًا؟'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('إلغاء'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('حذف', style: TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
    if (confirm != true || !mounted) return;
    setState(() => _deletingId = document.id);
    try {
      await document.reference.delete();
      _showNotice('تم حذف الإعلان بنجاح');
    } on FirebaseException catch (error) {
      _showNotice(
        error.code == 'permission-denied'
            ? 'ليس لديك صلاحية لحذف الإعلانات'
            : 'تعذر حذف الإعلان، حاول مرة أخرى',
      );
    } catch (_) {
      _showNotice('تعذر حذف الإعلان، حاول مرة أخرى');
    } finally {
      if (mounted) setState(() => _deletingId = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: _announcementsStream,
      builder: (context, snapshot) {
        return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
          stream: upgradedFirebaseBackend && widget.isAdmin
              ? hiddenStream
              : null,
          builder: (context, hiddenSnapshot) {
            final visible = snapshot.data;
            final hidden = hiddenSnapshot.data;
            final publicConfirmed =
                visible != null &&
                !visible.metadata.isFromCache &&
                !visible.metadata.hasPendingWrites;
            final privateConfirmed =
                hidden != null &&
                !hidden.metadata.isFromCache &&
                !hidden.metadata.hasPendingWrites;
            final docs = [
              if (publicConfirmed) ...visible.docs,
              if (upgradedFirebaseBackend &&
                  widget.isAdmin &&
                  !hiddenSnapshot.hasError &&
                  privateConfirmed)
                ...hidden.docs,
            ];
            int published(Map<String, dynamic> data) {
              final date = data['publishedAt'];
              return date is Timestamp ? date.millisecondsSinceEpoch : 0;
            }

            docs.sort(
              (a, b) => published(b.data()).compareTo(published(a.data())),
            );
            return Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 750),
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(18, 22, 18, 28),
                  children: [
                    const MosqueSectionHeader(
                      emoji: '📢',
                      title: 'إعلانات المسجد',
                      subtitle: 'تابع آخر الإعلانات والمستجدات',
                      accent: MosquePalette.amber,
                    ),
                    const SizedBox(height: 24),
                    if (widget.isAdmin) ...[
                      FilledButton.icon(
                        onPressed: _deletingId == null
                            ? () => _openEditor()
                            : null,
                        icon: const Icon(Icons.add_circle_outline),
                        label: const Text('إضافة إعلان جديد'),
                      ),
                      const SizedBox(height: 24),
                    ],
                    if (upgradedFirebaseBackend &&
                        widget.isAdmin &&
                        hiddenSnapshot.hasError)
                      const Text('تعذر تحميل الإعلانات المخفية'),
                    if (snapshot.hasError)
                      const _StatusMessage(
                        icon: Icons.error_outline,
                        message: 'تعذر تحميل الإعلانات، حاول لاحقًا',
                      )
                    else if (!snapshot.hasData)
                      const Padding(
                        padding: EdgeInsets.only(top: 60),
                        child: Center(child: CircularProgressIndicator()),
                      )
                    else if (!publicConfirmed && docs.isEmpty)
                      const Text(
                        'يلزم اتصال بالخادم للتحقق من الإعلانات الحالية',
                      )
                    else if (docs.isEmpty)
                      const _StatusMessage(
                        icon: Icons.inbox_outlined,
                        message: 'لا توجد إعلانات حاليًا',
                      )
                    else
                      ...docs.map(
                        (document) => Padding(
                          padding: const EdgeInsets.only(bottom: 16),
                          child: AnnouncementCard(
                            data: document.data(),
                            hidden:
                                document.reference.parent.id ==
                                'hidden_announcements',
                            isAdmin: widget.isAdmin,
                            isDeleting: _deletingId == document.id,
                            onEdit:
                                _deletingId == null &&
                                    document.data()['coverRotation'] == null
                                ? () => _openEditor(document: document)
                                : null,
                            onDelete: _deletingId == null
                                ? () => _deleteAnnouncement(document)
                                : null,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }
}

// Reusable card for an announcement.
class AnnouncementCard extends StatelessWidget {
  final Map<String, dynamic> data;
  final bool isAdmin;
  final bool isDeleting;
  final bool hidden;
  final VoidCallback? onEdit;
  final VoidCallback? onDelete;

  const AnnouncementCard({
    super.key,
    required this.data,
    this.isAdmin = false,
    this.isDeleting = false,
    this.hidden = false,
    this.onEdit,
    this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final title = (data['title'] ?? '').toString();
    final description = (data['description'] ?? '').toString();
    final isImportant = data['isImportant'] == true;
    final imageUrl = (data['imageUrl'] ?? '').toString().trim();
    final recording = data['kind'] == 'recordedLesson'
        ? _recordingUri(data['recordingUrl']?.toString() ?? '')
        : null;
    final publishedAt = data['publishedAt'];
    final DateTime? publishedDate = publishedAt is Timestamp
        ? publishedAt.toDate().toLocal()
        : null;

    String twoDigits(int number) => number.toString().padLeft(2, '0');

    return MosqueCardShell(
      accent: MosquePalette.amber,
      child: IntrinsicHeight(
        child: Row(
          textDirection: TextDirection.rtl,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              width: 6,
              decoration: const BoxDecoration(
                color: AnnouncementColors.dividerGold,
                borderRadius: BorderRadiusDirectional.only(
                  topStart: Radius.circular(22),
                  bottomStart: Radius.circular(22),
                ),
              ),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (hidden && isAdmin && data['coverRotation'] != null)
                      const Text('جارٍ تأمين صورة الإعلان…'),
                    if (hidden && isAdmin)
                      const MosqueTag(
                        text: 'مخفي عن المستخدمين',
                        color: MosquePalette.amber,
                        icon: Icons.visibility_off_outlined,
                      ),
                    if (isImportant) ...[
                      MosqueTag(
                        text: 'إعلان مهم',
                        color: isDark
                            ? const Color(0xFFFFD700)
                            : MosquePalette.amber,
                        icon: Icons.star_outline_rounded,
                      ),
                      const SizedBox(height: 14),
                    ],
                    AnnouncementLinkText(
                      title,
                      style: TextStyle(
                        fontSize: 22,
                        height: 1.35,
                        fontWeight: FontWeight.w800,
                        color: scheme.onSurface,
                      ),
                    ),
                    if (recording != null)
                      TextButton.icon(
                        icon: const Icon(Icons.play_circle_outline),
                        label: const Text('فتح الدرس المسجّل'),
                        onPressed: () async {
                          try {
                            if (await launchUrl(
                              recording,
                              mode: LaunchMode.externalApplication,
                            )) {
                              return;
                            }
                          } catch (_) {
                            /* Show the same actionable message for an unavailable player. */
                          }
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text('تعذر فتح رابط التسجيل'),
                              ),
                            );
                          }
                        },
                      ),
                    if (description.trim().isNotEmpty) ...[
                      const SizedBox(height: 13),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: MosquePalette.amber.withValues(
                            alpha: isDark ? .12 : .075,
                          ),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: AnnouncementLinkText(
                          description,
                          style: TextStyle(
                            fontSize: 16,
                            height: 1.7,
                            fontWeight: FontWeight.w500,
                            color: scheme.onSurface,
                          ),
                        ),
                      ),
                    ],
                    if (hidden && isAdmin && (data['imagePath'] ?? '') != '')
                      MosqueStoredImage(
                        path: data['imagePath'] as String,
                        zoomable: true,
                      )
                    else if (imageUrl.isNotEmpty) ...[
                      const SizedBox(height: 15),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(14),
                        child: ZoomablePublicationImage(
                          image: Image.network(
                            imageUrl,
                            width: double.infinity,
                            fit: BoxFit.contain,
                            errorBuilder: (context, error, stackTrace) {
                              return Padding(
                                padding: const EdgeInsets.all(16),
                                child: Center(
                                  child: Text(
                                    'تعذر عرض الصورة',
                                    style: TextStyle(
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                      ),
                    ],
                    if (publishedDate != null) ...[
                      const SizedBox(height: 16),
                      const Divider(
                        color: AnnouncementColors.dividerGold,
                        thickness: 2,
                      ),
                      const SizedBox(height: 8),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: Wrap(
                          textDirection: TextDirection.ltr,
                          spacing: 180,
                          runSpacing: 8,
                          children: [
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              textDirection: TextDirection.ltr,
                              children: [
                                const Icon(
                                  Icons.calendar_today_outlined,
                                  size: 16,
                                  color: MosquePalette.amber,
                                ),
                                const SizedBox(width: 7),
                                Text(
                                  '${twoDigits(publishedDate.day)}/'
                                  '${twoDigits(publishedDate.month)}/'
                                  '${publishedDate.year}',
                                  textDirection: TextDirection.ltr,
                                  style: TextStyle(
                                    color: scheme.onSurfaceVariant,
                                    fontSize: 13,
                                  ),
                                ),
                              ],
                            ),
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              textDirection: TextDirection.ltr,
                              children: [
                                const Icon(
                                  Icons.access_time_outlined,
                                  size: 16,
                                  color: MosquePalette.amber,
                                ),
                                const SizedBox(width: 7),
                                Text(
                                  '${twoDigits(publishedDate.hour)}:'
                                  '${twoDigits(publishedDate.minute)}',
                                  textDirection: TextDirection.ltr,
                                  style: TextStyle(
                                    color: scheme.onSurfaceVariant,
                                    fontSize: 13,
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                    if (isAdmin) ...[
                      const SizedBox(height: 12),
                      Divider(color: scheme.outlineVariant),
                      const SizedBox(height: 9),
                      Wrap(
                        textDirection: TextDirection.rtl,
                        spacing: 9,
                        runSpacing: 8,
                        children: [
                          OutlinedButton.icon(
                            onPressed: onEdit,
                            icon: const Icon(Icons.edit_outlined),
                            label: const Text('تعديل'),
                          ),
                          OutlinedButton.icon(
                            onPressed: onDelete,
                            icon: isDeleting
                                ? const SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(Icons.delete_outline),
                            label: const Text('حذف'),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _StatusMessage extends StatelessWidget {
  final IconData icon;
  final String message;

  const _StatusMessage({required this.icon, required this.message});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 70),
      child: Center(
        child: Column(
          children: [
            Icon(icon, size: 55, color: AnnouncementColors.gold),
            const SizedBox(height: 16),
            Text(
              message,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 16,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class AnnouncementEditorDialog extends StatefulWidget {
  final DocumentSnapshot<Map<String, dynamic>>? document;

  const AnnouncementEditorDialog({super.key, this.document});

  @override
  State<AnnouncementEditorDialog> createState() =>
      _AnnouncementEditorDialogState();
}

class _AnnouncementEditorDialogState extends State<AnnouncementEditorDialog> {
  static const int _maxImageBytes = 5 * 1024 * 1024;

  final _formKey = GlobalKey<FormState>();
  final _titleController = TextEditingController();
  final _descriptionController = TextEditingController();
  final _reminderController = TextEditingController();
  bool _reminder = false;
  String? _submittedReminder;
  String? _reminderRequestId;
  String? _reminderError;
  String? _reviewedNewsTitle;
  bool recordedLesson = false;
  String recordingUrl = '';
  bool _isImportant = false;
  bool _isSaving = false;
  Uint8List? _newImage;
  String? _imageContentType;
  String? _extension;
  bool _removeCurrentImage = false;
  String _existingImageUrl = '';
  String _existingImagePath = '';

  late bool _storedHidden;
  bool _refreshLocation = false;
  late bool _visible;
  late final _publicRef = FirebaseFirestore.instance
      .collection('announcements')
      .doc(widget.document?.id);
  DocumentReference<Map<String, dynamic>> get _hiddenRef => FirebaseFirestore
      .instance
      .collection('hidden_announcements')
      .doc(_publicRef.id);

  Future<void> _move(bool hidden) async {
    _refreshLocation = true;
    await FirebaseFunctions.instanceFor(region: 'us-central1')
        .httpsCallable('setAnnouncementHidden')
        .call({'id': _publicRef.id, 'hidden': hidden});
  }

  @override
  void initState() {
    super.initState();
    _storedHidden =
        widget.document?.reference.parent.id == 'hidden_announcements';
    _visible = !_storedHidden;
    final data = widget.document?.data();
    if (data == null) return;
    _titleController.text = (data['title'] ?? '').toString();
    _descriptionController.text = (data['description'] ?? '').toString();
    recordedLesson = data['kind'] == 'recordedLesson';
    recordingUrl = data['recordingUrl']?.toString() ?? '';
    _isImportant = data['isImportant'] == true;
    _existingImageUrl = (data['imageUrl'] ?? '').toString();
    _existingImagePath = (data['imagePath'] ?? '').toString();
  }

  @override
  void dispose() {
    _titleController.dispose();
    _descriptionController.dispose();
    _reminderController.dispose();
    super.dispose();
  }

  Future<void> _pickImage() async {
    if (_isSaving) return;
    try {
      final picked = await ImagePicker().pickImage(
        source: ImageSource.gallery,
        requestFullMetadata: false,
        maxWidth: 1600,
        imageQuality: 85,
      );
      if (picked == null) return;
      final bytes = await picked.readAsBytes();
      if (!mounted) return;
      if (bytes.isEmpty || bytes.length > _maxImageBytes) {
        _showError('حجم الصورة يجب ألا يتجاوز 5 ميغابايت');
        return;
      }
      final format = _detectImageFormat(bytes);
      if (format == null) {
        _showError('صيغة الصورة غير مدعومة. اختر JPEG أو PNG أو WebP');
        return;
      }
      setState(() {
        _newImage = bytes;
        _imageContentType = format.$1;
        _extension = format.$2;
        _removeCurrentImage = false;
      });
    } catch (_) {
      _showError('تعذر اختيار الصورة، حاول مرة أخرى');
    }
  }

  (String, String)? _detectImageFormat(Uint8List bytes) {
    if (bytes.length >= 3 &&
        bytes[0] == 0xff &&
        bytes[1] == 0xd8 &&
        bytes[2] == 0xff) {
      return ('image/jpeg', 'jpg');
    }
    if (bytes.length >= 8 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4e &&
        bytes[3] == 0x47 &&
        bytes[4] == 0x0d &&
        bytes[5] == 0x0a &&
        bytes[6] == 0x1a &&
        bytes[7] == 0x0a) {
      return ('image/png', 'png');
    }
    if (bytes.length >= 12 &&
        String.fromCharCodes(bytes.sublist(0, 4)) == 'RIFF' &&
        String.fromCharCodes(bytes.sublist(8, 12)) == 'WEBP') {
      return ('image/webp', 'webp');
    }
    return null;
  }

  void _showError(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _cleanupImage(String id, String path) async {
    try {
      if (upgradedFirebaseBackend) {
        await FirebaseFunctions.instanceFor(region: 'us-central1')
            .httpsCallable('cleanupUnreferencedAnnouncementCover')
            .call({'id': id, 'path': path});
      } else {
        await FirebaseStorage.instance.ref(path).delete();
      }
    } on FirebaseException {
      // Cleanup is best effort. Preserve the outcome of the Firestore save.
    }
  }

  Future<void> _sendReminder() async {
    if (_isSaving || !_formKey.currentState!.validate()) return;
    setState(() {
      _isSaving = true;
      _reminderError = null;
    });
    final text = _reminderController.text;
    try {
      if (_submittedReminder != text) {
        final random = Random.secure();
        _reminderRequestId = List.generate(
          16,
          (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
        ).join();
        _submittedReminder = text;
      }
      await PublicInstallation.confirmPublisher();
      final result = await FirebaseFunctions.instanceFor(region: 'us-central1')
          .httpsCallable(
            'sendPublicReminder',
            options: HttpsCallableOptions(timeout: const Duration(minutes: 9)),
          )
          .call({'requestId': _reminderRequestId, 'description': text});
      final sent = result.data['sent'] as int;
      final unsuccessful = result.data['unsuccessful'] as int;
      if (!mounted) return;
      if (sent == 0 && unsuccessful > 0) {
        _reminderError = 'تعذّر إرسال التذكير. يرجى المحاولة مرة أخرى.';
        return;
      }
      _showError('تم إرسال التذكير بنجاح.');
      Navigator.of(context).pop();
    } catch (_) {
      _reminderError = 'تعذّر إرسال التذكير. يرجى المحاولة مرة أخرى.';
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  Future<void> _save() async {
    if (_isSaving || !_formKey.currentState!.validate()) return;
    final approvedNewsTitle = widget.document == null && !recordedLesson &&
        _reviewedNewsTitle == _titleController.text.trim()
        ? _reviewedNewsTitle
        : null;
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) {
      _showError('يرجى تسجيل الدخول أولًا');
      return;
    }
    setState(() => _isSaving = true);
    final id = _publicRef.id;
    String? uploadedPath;
    try {
      if (_refreshLocation) {
        const server = GetOptions(source: Source.server);
        var current = await _hiddenRef.get(server);
        _storedHidden = current.exists;
        if (!current.exists) current = await _publicRef.get(server);
        if (!current.exists) throw StateError('Announcement deleted.');
        _existingImagePath = current.data()?['imagePath'] as String? ?? '';
        _existingImageUrl = current.data()?['imageUrl'] as String? ?? '';
        _refreshLocation = false;
      }
      // Retire the public document and any bearer URL before saving private edits.
      if (widget.document != null && !_visible && !_storedHidden) {
        await _move(true);
        final hidden = await _hiddenRef.get(
          const GetOptions(source: Source.server),
        );
        if (!hidden.exists) throw StateError('Announcement moved.');
        _storedHidden = true;
        _existingImagePath = hidden.data()?['imagePath'] as String? ?? '';
        _existingImageUrl = '';
        _refreshLocation = false;
      }
      final oldImagePath = _existingImagePath;
      var nextImagePath = _removeCurrentImage ? '' : oldImagePath;
      var nextImageUrl = _removeCurrentImage ? '' : _existingImageUrl;
      if (_newImage != null) {
        final path =
            'announcements/$id/images/'
            'cover_${DateTime.now().microsecondsSinceEpoch}.$_extension';
        final imageRef = FirebaseStorage.instance.ref(path);
        uploadedPath = path;
        await imageRef.putData(
          _newImage!,
          SettableMetadata(contentType: _imageContentType),
        );
        nextImageUrl = (_storedHidden || !_visible)
            ? ''
            : await imageRef.getDownloadURL();
        nextImagePath = path;
      }

      final fields = {
        if (recordedLesson) ...{
          'kind': 'recordedLesson',
          'recordingUrl': recordingUrl.trim(),
        },
        'title': approvedNewsTitle ?? _titleController.text.trim(),
        'description': _descriptionController.text.trim(),
        'isImportant': _isImportant,
        'imageUrl': nextImageUrl,
        'imagePath': nextImagePath,
      };
      if (widget.document == null) {
        await PublicInstallation.confirmPublisher();
        if (_visible) {
          await _publicRef.set({
            ...fields,
            'pushTitleReviewed': approvedNewsTitle != null,
            'publishedAt': FieldValue.serverTimestamp(),
            'createdBy': user.uid,
          });
        } else {
          await FirebaseFunctions.instanceFor(region: 'us-central1')
              .httpsCallable('createHiddenAnnouncement')
              .call({
                ...fields,
                'id': id,
                'sendNotification': true,
                'reviewedPushTitle': ?approvedNewsTitle,
              });
        }
      } else {
        final reference = _storedHidden ? _hiddenRef : _publicRef;
        await reference.update({
          ...fields,
          'updatedAt': FieldValue.serverTimestamp(),
        });
      }
      uploadedPath = null; // The saved announcement now owns this image.
      if (_isOwnedImagePath(id, oldImagePath) &&
          oldImagePath != nextImagePath) {
        await _cleanupImage(id, oldImagePath);
      }
      _existingImagePath = nextImagePath;
      _existingImageUrl = nextImageUrl;
      _newImage = null;
      _removeCurrentImage = false;
      // Publish only after saving edits in the admin-only collection.
      if (_storedHidden && _visible) await _move(false);
      if (mounted) Navigator.of(context).pop(true);
    } on FirebaseException catch (error) {
      // If Firestore failed after upload, remove the unreferenced new image.
      if (uploadedPath != null) {
        await _cleanupImage(id, uploadedPath);
      }
      _showError(
        error.code == 'permission-denied' || error.code == 'unauthorized'
            ? 'ليس لديك صلاحية لحفظ الإعلان أو صورته'
            : error.code == 'already-exists'
            ? 'حُفظ الإعلان مسبقًا. افتحه من القائمة للتحقق من محتواه.'
            : error.code == 'bucket-not-found'
            ? 'يرجى إعداد Firebase Storage أولًا'
            : 'تعذر حفظ الإعلان، حاول مرة أخرى',
      );
    } catch (_) {
      if (uploadedPath != null) {
        await _cleanupImage(id, uploadedPath);
      }
      _showError('تعذر حفظ الإعلان، حاول مرة أخرى');
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final privatePreview = _storedHidden && _existingImagePath.isNotEmpty;
    final showOldImage =
        _newImage == null &&
        !_removeCurrentImage &&
        (privatePreview || _existingImageUrl.isNotEmpty);
    final visibilityAtBottom =
        upgradedFirebaseBackend && widget.document == null;
    final visibilityControl = SwitchListTile(
      contentPadding: EdgeInsets.zero,
      title: const Text('إظهار الإعلان للمستخدمين'),
      subtitle: const Text('عند الإيقاف يبقى الإعلان ظاهرًا للمسؤولين فقط'),
      value: _visible,
      onChanged: _isSaving ? null : (value) => setState(() => _visible = value),
    );
    final descriptionField = TextFormField(
      controller: _descriptionController,
      maxLength: 2000,
      maxLines: 5,
      decoration: const InputDecoration(
        labelText: 'تفاصيل الإعلان (اختياري)',
        alignLabelWithHint: true,
        border: OutlineInputBorder(),
      ),
    );
    final dialog = AlertDialog(
      title: Text(
        _reminder
            ? 'إرسال تذكير'
            : widget.document == null
            ? 'إضافة إعلان جديد'
            : 'تعديل الإعلان',
      ),
      content: SingleChildScrollView(
        child: SizedBox(
          width: 420,
          child: Form(
            key: _formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (widget.document == null && upgradedFirebaseBackend) ...[
                  SegmentedButton<bool>(
                    segments: const [
                      ButtonSegment(value: false, label: Text('إعلان')),
                      ButtonSegment(value: true, label: Text('تذكير')),
                    ],
                    selected: {_reminder},
                    onSelectionChanged: _isSaving
                        ? null
                        : (choice) => setState(() => _reminder = choice.single),
                  ),
                  const SizedBox(height: 12),
                ],
                if (_reminder) ...[
                  TextFormField(
                    key: const ValueKey('reminder-description'),
                    controller: _reminderController,
                    enabled: !_isSaving,
                    minLines: 3,
                    maxLines: 6,
                    decoration: const InputDecoration(
                      labelText: 'وصف التذكير',
                      alignLabelWithHint: true,
                      border: OutlineInputBorder(),
                    ),
                    validator: (value) {
                      if (value == null || value.trim().isEmpty) {
                        return 'يرجى إدخال وصف التذكير';
                      }
                      if (utf8.encode(jsonEncode(value)).length > 3500) {
                        return 'نص التذكير أطول من الحد المسموح للإشعار';
                      }
                      return null;
                    },
                  ),
                  if (_reminderError != null)
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        _reminderError!,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ),
                ] else ...[
                  TextFormField(
                    controller: _titleController,
                    maxLength: 120,
                    textInputAction: TextInputAction.next,
                    decoration: const InputDecoration(
                      labelText: 'عنوان الإعلان',
                      border: OutlineInputBorder(),
                    ),
                    validator: (value) {
                      final title = (value ?? '').trim();
                      if (title.isEmpty) return 'يرجى إدخال عنوان الإعلان';
                      return null;
                    },
                  ),
                  if (upgradedFirebaseBackend && widget.document == null && !recordedLesson)
                    NotificationTitleReview(
                      controller: _titleController,
                      reviewedTitle: _reviewedNewsTitle,
                      onChanged: _isSaving ? null : (v) => setState(() => _reviewedNewsTitle = v),
                    ),
                  if (upgradedFirebaseBackend && widget.document != null)
                    visibilityControl,
                  if (upgradedFirebaseBackend && widget.document == null)
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('درس مسجّل'),
                      value: recordedLesson,
                      onChanged: _isSaving
                          ? null
                          : (value) =>
                                setState(() => recordedLesson = value == true),
                    ),
                  if (recordedLesson)
                    TextFormField(
                      initialValue: recordingUrl,
                      maxLength: 2048,
                      textDirection: TextDirection.ltr,
                      keyboardType: TextInputType.url,
                      decoration: const InputDecoration(
                        labelText: 'رابط التسجيل',
                      ),
                      onChanged: (v) => recordingUrl = v,
                      validator: (v) => _recordingUri(v ?? '') == null
                          ? 'أدخل رابط تسجيل آمنًا يبدأ بـ https'
                          : null,
                    ),
                  if (!visibilityAtBottom) ...[
                    const SizedBox(height: 12),
                    descriptionField,
                  ],
                  CheckboxListTile(
                    title: const Text('إعلان مهم'),
                    value: _isImportant,
                    activeColor: AnnouncementColors.gold,
                    contentPadding: EdgeInsets.zero,
                    onChanged: _isSaving
                        ? null
                        : (value) =>
                              setState(() => _isImportant = value ?? false),
                  ),
                  const SizedBox(height: 6),
                  OutlinedButton.icon(
                    onPressed: _isSaving ? null : _pickImage,
                    icon: const Icon(Icons.add_photo_alternate_outlined),
                    label: Text(
                      _newImage != null || showOldImage
                          ? 'تغيير الصورة'
                          : 'إضافة صورة (اختياري)',
                    ),
                  ),
                  if (_newImage != null || showOldImage) ...[
                    const SizedBox(height: 10),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(12),
                      child: _newImage != null
                          ? Image.memory(
                              _newImage!,
                              height: 150,
                              width: double.infinity,
                              fit: BoxFit.contain,
                            )
                          : privatePreview
                          ? MosqueStoredImage(
                              path: _existingImagePath,
                              height: 150,
                            )
                          : Image.network(
                              _existingImageUrl,
                              height: 150,
                              width: double.infinity,
                              fit: BoxFit.contain,
                            ),
                    ),
                    TextButton.icon(
                      onPressed: _isSaving
                          ? null
                          : () => setState(() {
                              _newImage = null;
                              _removeCurrentImage = true;
                            }),
                      icon: const Icon(Icons.close, color: Colors.red),
                      label: const Text(
                        'إزالة الصورة',
                        style: TextStyle(color: Colors.red),
                      ),
                    ),
                  ],
                  if (visibilityAtBottom) ...[
                    const SizedBox(height: 12),
                    descriptionField,
                    visibilityControl,
                  ],
                ],
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _isSaving ? null : () => Navigator.of(context).pop(),
          child: const Text('إلغاء'),
        ),
        ElevatedButton(
          onPressed: _isSaving
              ? null
              : _reminder
              ? _sendReminder
              : _save,
          style: ElevatedButton.styleFrom(
            backgroundColor: AnnouncementColors.gold,
            foregroundColor: Colors.white,
          ),
          child: _isSaving
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(
                  _reminder
                      ? 'إرسال'
                      : widget.document != null
                      ? 'حفظ التعديلات'
                      : (_visible ? 'نشر الإعلان' : 'حفظ الإعلان المخفي'),
                ),
        ),
      ],
    );
    return _reminder ? PopScope(canPop: !_isSaving, child: dialog) : dialog;
  }
}

bool _isOwnedImagePath(String announcementId, String path) {
  return path.startsWith('announcements/$announcementId/images/');
}

Uri? _recordingUri(String value) {
  final uri = Uri.tryParse(value.trim());
  return uri != null &&
          uri.scheme == 'https' &&
          uri.hasAuthority &&
          uri.host.isNotEmpty &&
          uri.userInfo.isEmpty
      ? uri
      : null;
}
