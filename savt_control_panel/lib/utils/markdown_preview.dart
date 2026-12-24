/// Удаляет маркеры Markdown из текста для компактного превью
/// в списке чатов и push-уведомлениях (без потери snake_case имён).
String stripMarkdownForPreview(String raw) {
  if (raw.isEmpty) return raw;

  var result = raw.replaceAll('\r\n', '\n');

  // Убираем разделители ограждённых блоков кода (```lang)
  result = result.replaceAll(RegExp(r'```[^\n]*\n?'), ' ');

  final lines = result.split('\n');
  final cleanedLines = <String>[];

  for (var line in lines) {
    var l = line.trim();
    if (l.isEmpty) continue;

    // Снимаем маркеры цитаты (> )
    while (l.startsWith('>')) {
      l = l.substring(1).trimLeft();
    }

    // Снимаем маркеры заголовков (# )
    l = l.replaceFirst(RegExp(r'^#{1,6}\s+'), '');

    // Снимаем маркеры маркированных списков (- item / * item)
    l = l.replaceFirst(RegExp(r'^[-*•]\s+'), '');

    if (l.isNotEmpty) {
      cleanedLines.add(l);
    }
  }

  result = cleanedLines.join(' ');

  // [текст](url) -> текст
  result = result.replaceAllMapped(
    RegExp(r'\[([^\]]+)\]\(([^)]+)\)'),
    (m) => m.group(1) ?? '',
  );

  // Инлайн-код `code` -> code
  result = result.replaceAll('`', '');

  // Жирный / курсив: **text**, __text__, *text*
  result = result.replaceAll('**', '');
  result = result.replaceAll('__', '');
  result = result.replaceAll('*', '');

  // Курсив _text_ только на границах слов (не ломаем warranty_status и т.п.)
  result = result.replaceAllMapped(
    RegExp(r'(^|[^\w\u0400-\u04FF])_([^_\n]+?)_(?=$|[^\w\u0400-\u04FF])'),
    (m) => '${m.group(1)}${m.group(2)}',
  );

  // Схлопываем лишние пробелы
  result = result.replaceAll(RegExp(r'\s+'), ' ').trim();
  return result;
}
