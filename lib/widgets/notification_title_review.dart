import 'package:material_ui/material_ui.dart';

class NotificationTitleReview extends StatelessWidget {
  const NotificationTitleReview({
    super.key,
    required this.controller,
    required this.reviewedTitle,
    required this.onChanged,
  });

  final TextEditingController controller;
  final String? reviewedTitle;
  final ValueChanged<String?>? onChanged;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<TextEditingValue>(
    valueListenable: controller,
    builder: (context, value, child) {
      final title = value.text.trim();
      return CheckboxListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('عرض العنوان في الإشعار'),
        subtitle: const Text(
          'أؤكد أن العنوان خالٍ من أسماء الأشخاص وبياناتهم الشخصية. '
          'قد يظهر على شاشة القفل.',
        ),
        value: title.isNotEmpty && title == reviewedTitle,
        onChanged: title.isEmpty || onChanged == null
            ? null
            : (checked) => onChanged!(checked == true ? title : null),
      );
    },
  );
}
