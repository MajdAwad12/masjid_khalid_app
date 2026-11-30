import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

/// Keeps the original text, including punctuation and line breaks, in one paragraph.
class AnnouncementLinkText extends StatefulWidget {
  const AnnouncementLinkText(this.text, {super.key, required this.style});

  final String text;
  final TextStyle style;

  @override
  State<AnnouncementLinkText> createState() => _AnnouncementLinkTextState();
}

class _AnnouncementLinkTextState extends State<AnnouncementLinkText> {
  static final _candidate = RegExp(
    r'''(?:^|[\s(\[{"'«“‘،؛])((?:https?://|www\.)[^\s<>"'«»“”‘’،؛؟]+)''',
    caseSensitive: false,
  );
  static final _trailingPunctuation = RegExp(r'[.,!?;:…]+$');
  static final _badEscape = RegExp(r'%(?![a-fA-F0-9]{2})');
  static final _hostLabel = RegExp(
    r'^[\p{L}\p{N}](?:[\p{L}\p{M}\p{N}-]{0,61}[\p{L}\p{M}\p{N}])?$',
    unicode: true,
  );

  final _links = <({int start, int end, TapGestureRecognizer tap})>[];

  @override
  void initState() {
    super.initState();
    _parseLinks();
  }

  @override
  void didUpdateWidget(AnnouncementLinkText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text) {
      _clearLinks();
      _parseLinks();
    }
  }

  void _parseLinks() {
    for (final match in _candidate.allMatches(widget.text)) {
      final candidate = match[1]!;
      var label = candidate.replaceFirst(_trailingPunctuation, '');
      // Keep balanced delimiters in paths such as /wiki/Medina_(city).
      for (final (open, close) in [('(', ')'), ('[', ']'), ('{', '}')]) {
        final excess =
            close.allMatches(label).length - open.allMatches(label).length;
        for (var i = 0; i < excess && label.endsWith(close); i++) {
          label = label.substring(0, label.length - 1);
        }
      }
      final uri = _webAddress(label);
      if (uri == null) continue;
      final start = match.end - candidate.length;
      _links.add((
        start: start,
        end: start + label.length,
        tap: TapGestureRecognizer()..onTap = () => _open(uri),
      ));
    }
  }

  Uri? _webAddress(String label) {
    if (label.contains('\\') || _badEscape.hasMatch(label)) return null;
    final value = label.toLowerCase().startsWith('www.')
        ? 'https://$label'
        : label;
    try {
      final uri = Uri.parse(value);
      if ((uri.scheme != 'https' && uri.scheme != 'http') ||
          uri.host.isEmpty ||
          uri.authority.contains('@') ||
          uri.port < 1 ||
          uri.port > 65535) {
        return null;
      }
      // Uri.parse already validates bracketed IPv6 literals.
      if (!uri.host.contains(':') &&
          !Uri.decodeComponent(uri.host)
              .split('.')
              .every(_hostLabel.hasMatch)) {
        return null;
      }
      return uri;
    } on FormatException {
      return null;
    }
  }

  Future<void> _open(Uri uri) async {
    try {
      if (await launchUrl(uri, mode: LaunchMode.externalApplication)) return;
    } catch (_) {
      // The device may have no available browser.
    }
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('تعذر فتح الرابط')));
    }
  }

  void _clearLinks() {
    for (final link in _links) {
      link.tap.dispose();
    }
    _links.clear();
  }

  @override
  void dispose() {
    _clearLinks();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_links.isEmpty) return Text(widget.text, style: widget.style);
    final linkStyle = TextStyle(
      color: Theme.of(context).colorScheme.primary,
      decoration: TextDecoration.underline,
    );
    final spans = <TextSpan>[];
    var start = 0;
    for (final link in _links) {
      spans.add(TextSpan(text: widget.text.substring(start, link.start)));
      spans.add(
        TextSpan(
          text: widget.text.substring(link.start, link.end),
          style: linkStyle,
          recognizer: link.tap,
        ),
      );
      start = link.end;
    }
    spans.add(TextSpan(text: widget.text.substring(start)));
    return Text.rich(TextSpan(children: spans), style: widget.style);
  }
}
