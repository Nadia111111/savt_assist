import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

/// Проверяет, что ссылка использует безопасную схему `http` или `https`.
bool isAllowedHttpUrl(String rawUrl) {
  final uri = Uri.tryParse(rawUrl.trim());
  if (uri == null) return false;
  final scheme = uri.scheme.toLowerCase();
  return (scheme == 'http' || scheme == 'https') && uri.host.isNotEmpty;
}

/// Открывает URL во внешнем браузере только при допустимой схеме `http`/`https`.
Future<bool> launchAllowedHttpUrl(String rawUrl) async {
  final trimmed = rawUrl.trim();
  if (!isAllowedHttpUrl(trimmed)) return false;
  final uri = Uri.tryParse(trimmed);
  if (uri == null) return false;
  return launchUrl(uri, mode: LaunchMode.externalApplication);
}

/// Извлекает уникальные `http`/`https` ссылки из текста (включая Markdown-ссылки `[label](url)`).
List<String> extractHttpUrls(String text) {
  final seen = <String>{};
  final urls = <String>[];
  for (final line in text.replaceAll('\r\n', '\n').split('\n')) {
    for (final token in parseInlineMarkdown(line)) {
      if (token.url != null && seen.add(token.url!)) {
        urls.add(token.url!);
      }
    }
  }
  return urls;
}

class MarkdownInlineToken {
  final String text;
  final bool bold;
  final bool italic;
  final bool code;
  final String? url;

  const MarkdownInlineToken({
    required this.text,
    this.bold = false,
    this.italic = false,
    this.code = false,
    this.url,
  });
}

/// Разбирает инлайн-Markdown (`**`, `__`, `*`, `_`, `` ` ``, `[text](url)`, голые `http/https` ссылки).
/// Сырой HTML не интерпретируется и остаётся обычным текстом.
List<MarkdownInlineToken> parseInlineMarkdown(
  String input, {
  bool bold = false,
  bool italic = false,
}) {
  final List<MarkdownInlineToken> tokens = [];
  final StringBuffer plain = StringBuffer();

  void flushPlain() {
    if (plain.isNotEmpty) {
      tokens.add(MarkdownInlineToken(
        text: plain.toString(),
        bold: bold,
        italic: italic,
      ));
      plain.clear();
    }
  }

  int i = 0;
  final len = input.length;

  bool isWordChar(int index) {
    if (index < 0 || index >= len) return false;
    final code = input.codeUnitAt(index);
    final isAsciiAlphaNum = (code >= 48 && code <= 57) ||
        (code >= 65 && code <= 90) ||
        (code >= 97 && code <= 122);
    final isCyrillic = (code >= 0x0400 && code <= 0x04FF);
    return isAsciiAlphaNum || isCyrillic;
  }

  while (i < len) {
    // 1. Инлайн-код: `...`
    if (input[i] == '`') {
      final end = input.indexOf('`', i + 1);
      if (end != -1 && end > i + 1) {
        final codeText = input.substring(i + 1, end);
        if (!codeText.contains('\n')) {
          flushPlain();
          tokens.add(MarkdownInlineToken(
            text: codeText,
            bold: bold,
            italic: italic,
            code: true,
          ));
          i = end + 1;
          continue;
        }
      }
    }

    // 2. Markdown-ссылка: [label](url)
    if (input[i] == '[') {
      final closeBracket = input.indexOf(']', i + 1);
      if (closeBracket != -1 &&
          closeBracket + 1 < len &&
          input[closeBracket + 1] == '(') {
        final closeParen = input.indexOf(')', closeBracket + 2);
        if (closeParen != -1) {
          final label = input.substring(i + 1, closeBracket);
          final url = input.substring(closeBracket + 2, closeParen).trim();
          if (label.isNotEmpty && !label.contains('\n')) {
            flushPlain();
            tokens.add(MarkdownInlineToken(
              text: label,
              bold: bold,
              italic: italic,
              url: isAllowedHttpUrl(url) ? url : null,
            ));
            i = closeParen + 1;
            continue;
          }
        }
      }
    }

    // 3. Голый http/https URL
    if ((input.startsWith('https://', i) || input.startsWith('http://', i))) {
      final urlMatch =
          RegExp(r'https?://[^\s<>\[\]]+').matchAsPrefix(input, i);
      if (urlMatch != null) {
        var rawUrl = urlMatch.group(0)!;
        while (rawUrl.length > 8 &&
            (rawUrl.endsWith('.') ||
                rawUrl.endsWith(',') ||
                rawUrl.endsWith(';') ||
                rawUrl.endsWith(':') ||
                rawUrl.endsWith('!') ||
                rawUrl.endsWith('?'))) {
          rawUrl = rawUrl.substring(0, rawUrl.length - 1);
        }
        if (rawUrl.endsWith(')') &&
            '('.allMatches(rawUrl).length < ')'.allMatches(rawUrl).length) {
          rawUrl = rawUrl.substring(0, rawUrl.length - 1);
        }
        if (isAllowedHttpUrl(rawUrl)) {
          flushPlain();
          tokens.add(MarkdownInlineToken(
            text: rawUrl,
            bold: bold,
            italic: italic,
            url: rawUrl,
          ));
          i += rawUrl.length;
          continue;
        }
      }
    }

    // 4. ***...*** или ___...___
    if (i + 2 < len &&
        (input.startsWith('***', i) || input.startsWith('___', i))) {
      final marker = input.substring(i, i + 3);
      final end = input.indexOf(marker, i + 3);
      if (end != -1 && end > i + 3) {
        flushPlain();
        tokens.addAll(parseInlineMarkdown(
          input.substring(i + 3, end),
          bold: true,
          italic: true,
        ));
        i = end + 3;
        continue;
      }
    }

    // 5. Жирный **...** или __...__
    if (i + 1 < len &&
        (input.startsWith('**', i) || input.startsWith('__', i))) {
      final marker = input.substring(i, i + 2);
      final end = input.indexOf(marker, i + 2);
      if (end != -1 && end > i + 2) {
        flushPlain();
        tokens.addAll(parseInlineMarkdown(
          input.substring(i + 2, end),
          bold: true,
          italic: italic,
        ));
        i = end + 2;
        continue;
      }
    }

    // 6. Курсив *...* или _..._ (с защитой snake_case)
    if (input[i] == '*' || input[i] == '_') {
      final marker = input[i];
      final canOpen = marker == '*' || !isWordChar(i - 1);
      if (canOpen && i + 1 < len && input[i + 1] != ' ') {
        int searchFrom = i + 1;
        int foundEnd = -1;
        while (searchFrom < len) {
          final candidate = input.indexOf(marker, searchFrom);
          if (candidate == -1) break;
          final notDouble =
              candidate + 1 >= len || input[candidate + 1] != marker;
          final validBoundary =
              marker == '*' || !isWordChar(candidate + 1);
          if (candidate > i + 1 &&
              input[candidate - 1] != ' ' &&
              notDouble &&
              validBoundary) {
            foundEnd = candidate;
            break;
          }
          searchFrom = candidate + 1;
        }
        if (foundEnd != -1) {
          flushPlain();
          tokens.addAll(parseInlineMarkdown(
            input.substring(i + 1, foundEnd),
            bold: bold,
            italic: true,
          ));
          i = foundEnd + 1;
          continue;
        }
      }
    }

    plain.write(input[i]);
    i++;
  }

  flushPlain();
  return tokens;
}

enum _BlockKind { paragraph, blockquote, bulletList, orderedList, heading, codeBlock }

class _MarkdownBlock {
  final _BlockKind kind;
  final List<String> lines;
  final List<({String prefix, String text, double indent})> listItems;
  final int headingLevel;

  const _MarkdownBlock.paragraph(this.lines)
      : kind = _BlockKind.paragraph,
        listItems = const [],
        headingLevel = 0;

  const _MarkdownBlock.blockquote(this.lines)
      : kind = _BlockKind.blockquote,
        listItems = const [],
        headingLevel = 0;

  const _MarkdownBlock.list(this.kind, this.listItems)
      : lines = const [],
        headingLevel = 0;

  _MarkdownBlock.headingText(String text, this.headingLevel)
      : kind = _BlockKind.heading,
        lines = [text],
        listItems = const [];

  const _MarkdownBlock.codeBlock(this.lines)
      : kind = _BlockKind.codeBlock,
        listItems = const [],
        headingLevel = 0;
}

List<_MarkdownBlock> _parseBlocks(String raw) {
  final normalized = raw.replaceAll('\r\n', '\n');
  final lines = normalized.split('\n');
  final blocks = <_MarkdownBlock>[];

  final bulletRegex = RegExp(r'^(\s*)[-*]\s+(.*)$');
  final orderedRegex = RegExp(r'^(\s*)(\d+\.)\s+(.*)$');
  final headingRegex = RegExp(r'^\s*(#{1,6})\s+(.*)$');

  int i = 0;
  while (i < lines.length) {
    final line = lines[i];

    if (line.trim().isEmpty) {
      i++;
      continue;
    }

    // Ограждённый блок кода ```
    if (line.trimLeft().startsWith('```')) {
      final codeLines = <String>[];
      i++;
      while (i < lines.length && !lines[i].trimLeft().startsWith('```')) {
        codeLines.add(lines[i]);
        i++;
      }
      if (i < lines.length && lines[i].trimLeft().startsWith('```')) {
        i++;
      }
      blocks.add(_MarkdownBlock.codeBlock(codeLines));
      continue;
    }

    // Цитата >
    if (line.trimLeft().startsWith('>')) {
      final quoteLines = <String>[];
      while (i < lines.length && lines[i].trimLeft().startsWith('>')) {
        var stripped = lines[i].trimLeft().substring(1);
        if (stripped.startsWith(' ')) stripped = stripped.substring(1);
        quoteLines.add(stripped);
        i++;
      }
      blocks.add(_MarkdownBlock.blockquote(quoteLines));
      continue;
    }

    // Маркированный список - / *
    final bulletMatch = bulletRegex.firstMatch(line);
    if (bulletMatch != null) {
      final items = <({String prefix, String text, double indent})>[];
      while (i < lines.length) {
        final m = bulletRegex.firstMatch(lines[i]);
        if (m == null) break;
        final spaces = m.group(1)?.length ?? 0;
        items.add((
          prefix: '•',
          text: m.group(2) ?? '',
          indent: (spaces * 6.0).clamp(0.0, 24.0),
        ));
        i++;
      }
      blocks.add(_MarkdownBlock.list(_BlockKind.bulletList, items));
      continue;
    }

    // Нумерованный список 1. / 2.
    final orderedMatch = orderedRegex.firstMatch(line);
    if (orderedMatch != null) {
      final items = <({String prefix, String text, double indent})>[];
      while (i < lines.length) {
        final m = orderedRegex.firstMatch(lines[i]);
        if (m == null) break;
        final spaces = m.group(1)?.length ?? 0;
        items.add((
          prefix: m.group(2) ?? '1.',
          text: m.group(3) ?? '',
          indent: (spaces * 6.0).clamp(0.0, 24.0),
        ));
        i++;
      }
      blocks.add(_MarkdownBlock.list(_BlockKind.orderedList, items));
      continue;
    }

    // Заголовок #
    final headingMatch = headingRegex.firstMatch(line);
    if (headingMatch != null) {
      final level = headingMatch.group(1)?.length ?? 1;
      blocks.add(
        _MarkdownBlock.headingText(headingMatch.group(2) ?? '', level),
      );
      i++;
      continue;
    }

    // Обычный абзац (сохраняем одиночные переносы строк внутри абзаца!)
    final paraLines = <String>[];
    while (i < lines.length) {
      final cur = lines[i];
      if (cur.trim().isEmpty ||
          cur.trimLeft().startsWith('```') ||
          cur.trimLeft().startsWith('>') ||
          bulletRegex.hasMatch(cur) ||
          orderedRegex.hasMatch(cur) ||
          headingRegex.hasMatch(cur)) {
        break;
      }
      paraLines.add(cur);
      i++;
    }
    if (paraLines.isNotEmpty) {
      blocks.add(_MarkdownBlock.paragraph(paraLines));
    }
  }

  return blocks;
}

/// Виджет безопасного рендера базового Markdown в пузыре сообщения.
/// Сырой HTML не интерпретируется, поддерживаются одиночные переносы строк,
/// ссылки открываются только по `http`/`https`.
class MarkdownMessageText extends StatefulWidget {
  final String text;
  final Color textColor;
  final double fontSize;
  final Color linkColor;
  final Color? quoteBarColor;
  final void Function(String url)? onLinkTap;

  const MarkdownMessageText({
    super.key,
    required this.text,
    required this.textColor,
    required this.fontSize,
    required this.linkColor,
    this.quoteBarColor,
    this.onLinkTap,
  });

  /// Возвращает true, если текст многострочный или содержит блочные элементы Markdown.
  static bool hasBlockStructure(String text) {
    if (text.contains('\n')) return true;
    final blocks = _parseBlocks(text);
    if (blocks.length > 1) return true;
    if (blocks.length == 1 && blocks.first.kind != _BlockKind.paragraph) {
      return true;
    }
    return false;
  }

  @override
  State<MarkdownMessageText> createState() => _MarkdownMessageTextState();
}

class _MarkdownMessageTextState extends State<MarkdownMessageText> {
  final List<TapGestureRecognizer> _recognizers = [];

  @override
  void dispose() {
    _clearRecognizers();
    super.dispose();
  }

  void _clearRecognizers() {
    for (final r in _recognizers) {
      r.dispose();
    }
    _recognizers.clear();
  }

  TextSpan _buildInlineSpan(
    String lineText, {
    bool defaultBold = false,
    double? fontSizeOverride,
  }) {
    final tokens = parseInlineMarkdown(lineText, bold: defaultBold);
    final effectiveSize = fontSizeOverride ?? widget.fontSize;
    final spans = <InlineSpan>[];

    for (final token in tokens) {
      if (token.code) {
        spans.add(
          WidgetSpan(
            alignment: PlaceholderAlignment.baseline,
            baseline: TextBaseline.alphabetic,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
              margin: const EdgeInsets.symmetric(horizontal: 1),
              decoration: BoxDecoration(
                color: widget.textColor.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(5),
              ),
              child: Text(
                token.text,
                style: TextStyle(
                  fontFamily: 'monospace',
                  color: widget.textColor,
                  fontSize: (effectiveSize - 1).clamp(10.0, 24.0),
                  fontWeight:
                      token.bold ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
            ),
          ),
        );
        continue;
      }

      TapGestureRecognizer? recognizer;
      if (token.url != null && widget.onLinkTap != null) {
        recognizer = TapGestureRecognizer()
          ..onTap = () => widget.onLinkTap!(token.url!);
        _recognizers.add(recognizer);
      }

      spans.add(
        TextSpan(
          text: token.text,
          recognizer: recognizer,
          style: TextStyle(
            color: token.url != null ? widget.linkColor : widget.textColor,
            fontSize: effectiveSize,
            fontWeight: token.bold ? FontWeight.w700 : FontWeight.normal,
            fontStyle: token.italic ? FontStyle.italic : FontStyle.normal,
            decoration: token.url != null
                ? TextDecoration.underline
                : TextDecoration.none,
            decorationColor: token.url != null ? widget.linkColor : null,
            height: 1.35,
          ),
        ),
      );
    }

    return TextSpan(children: spans);
  }

  @override
  Widget build(BuildContext context) {
    _clearRecognizers();
    final blocks = _parseBlocks(widget.text);
    if (blocks.isEmpty) {
      return Text(
        widget.text,
        style: TextStyle(color: widget.textColor, fontSize: widget.fontSize),
      );
    }

    if (blocks.length == 1 && blocks.first.kind == _BlockKind.paragraph) {
      return Text.rich(
        _buildInlineSpan(blocks.first.lines.join('\n')),
      );
    }

    final children = <Widget>[];
    final barColor = widget.quoteBarColor ??
        widget.linkColor.withValues(alpha: 0.85);

    for (int bIdx = 0; bIdx < blocks.length; bIdx++) {
      final block = blocks[bIdx];
      if (bIdx > 0) {
        children.add(const SizedBox(height: 6));
      }

      switch (block.kind) {
        case _BlockKind.paragraph:
          children.add(
            Text.rich(
              _buildInlineSpan(block.lines.join('\n')),
            ),
          );
          break;

        case _BlockKind.heading:
          final delta = block.headingLevel == 1
              ? 3.0
              : (block.headingLevel == 2 ? 2.0 : 1.0);
          children.add(
            Text.rich(
              _buildInlineSpan(
                block.lines.join('\n'),
                defaultBold: true,
                fontSizeOverride: widget.fontSize + delta,
              ),
            ),
          );
          break;

        case _BlockKind.blockquote:
          children.add(
            Container(
              width: double.infinity,
              padding: const EdgeInsets.fromLTRB(10, 6, 8, 6),
              decoration: BoxDecoration(
                color: widget.textColor.withValues(alpha: 0.06),
                border: Border(
                  left: BorderSide(
                    color: barColor,
                    width: 3,
                  ),
                ),
                borderRadius: const BorderRadius.only(
                  topRight: Radius.circular(8),
                  bottomRight: Radius.circular(8),
                ),
              ),
              child: Text.rich(
                _buildInlineSpan(block.lines.join('\n')),
              ),
            ),
          );
          break;

        case _BlockKind.bulletList:
        case _BlockKind.orderedList:
          children.add(
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (int itemIdx = 0;
                    itemIdx < block.listItems.length;
                    itemIdx++) ...[
                  if (itemIdx > 0) const SizedBox(height: 3),
                  Padding(
                    padding: EdgeInsets.only(left: block.listItems[itemIdx].indent),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: Text(
                            block.listItems[itemIdx].prefix,
                            style: TextStyle(
                              color: widget.textColor,
                              fontSize: widget.fontSize,
                              fontWeight: FontWeight.w700,
                              height: 1.35,
                            ),
                          ),
                        ),
                        Expanded(
                          child: Text.rich(
                            _buildInlineSpan(block.listItems[itemIdx].text),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          );
          break;

        case _BlockKind.codeBlock:
          children.add(
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: widget.textColor.withValues(alpha: 0.09),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                block.lines.join('\n'),
                style: TextStyle(
                  fontFamily: 'monospace',
                  color: widget.textColor,
                  fontSize: (widget.fontSize - 1).clamp(10.0, 24.0),
                  height: 1.35,
                ),
              ),
            ),
          );
          break;
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: children,
    );
  }
}
