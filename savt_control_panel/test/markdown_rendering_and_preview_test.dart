import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:control_panel/services/chat_service.dart';
import 'package:control_panel/utils/markdown_preview.dart';
import 'package:control_panel/widgets/markdown_message_text.dart';

void main() {
  group('Markdown preview stripping', () {
    test('Strips **, *, `, >, #, - and links while keeping snake_case', () {
      const sample =
          '**Ответ Аси:**\n- Проверь `warranty_status`\n* Убедись в *настройках*\n> Важная цитата\nПодробнее [здесь](https://helper.savt.by)';
      final stripped = stripMarkdownForPreview(sample);

      expect(stripped.contains('**'), isFalse);
      expect(stripped.contains('*'), isFalse);
      expect(stripped.contains('`'), isFalse);
      expect(stripped.contains('>'), isFalse);
      expect(stripped, contains('Ответ Аси:'));
      expect(stripped, contains('warranty_status'));
      expect(stripped, contains('Важная цитата'));
      expect(stripped, contains('Подробнее здесь'));
    });

    test('ChatService.formatLastMessagePreview strips Markdown markers', () {
      final preview = ChatService.formatLastMessagePreview({
        'last_message_text': '**Внимание:** *ошибка* `E01`\n> Сбросьте питание',
      });
      expect(preview, equals('Внимание: ошибка E01 Сбросьте питание'));
    });
  });

  group('Inline Markdown parser & link safety', () {
    test('Parses bold, italic, code, http/https links and leaves raw HTML as text', () {
      final tokens = parseInlineMarkdown(
        '**Жирный** *курсив* `code_1` <b>HTML</b> [сайт](https://helper.savt.by) [опасно](javascript:alert(1))',
      );

      expect(tokens.any((t) => t.bold && t.text == 'Жирный'), isTrue);
      expect(tokens.any((t) => t.italic && t.text == 'курсив'), isTrue);
      expect(tokens.any((t) => t.code && t.text == 'code_1'), isTrue);
      expect(
        tokens.any((t) => !t.bold && !t.italic && t.text.contains('<b>HTML</b>')),
        isTrue,
      );
      expect(
        tokens.any((t) => t.text == 'сайт' && t.url == 'https://helper.savt.by'),
        isTrue,
      );
      expect(
        tokens.any((t) => t.text == 'опасно' && t.url == null),
        isTrue,
      );
    });

    test('Does not corrupt snake_case identifiers', () {
      final tokens = parseInlineMarkdown('Поле bot_text_color и font_size');
      final joined = tokens.map((t) => t.text).join();
      expect(joined, equals('Поле bot_text_color и font_size'));
      expect(tokens.any((t) => t.italic), isFalse);
    });

    test('isAllowedHttpUrl allows only http/https', () {
      expect(isAllowedHttpUrl('https://helper.savt.by/app'), isTrue);
      expect(isAllowedHttpUrl('http://localhost:8000'), isTrue);
      expect(isAllowedHttpUrl('javascript:alert(1)'), isFalse);
      expect(isAllowedHttpUrl('file:///etc/passwd'), isFalse);
      expect(isAllowedHttpUrl('data:text/html,<script>'), isFalse);
    });
  });

  group('MarkdownMessageText widget', () {
    testWidgets(
      'Renders lists, blockquotes, inline code, soft line breaks, raw HTML literal, fontSize & textColor',
      (tester) async {
        const botColor = Color(0xFF1A2B3C);
        final tappedUrls = <String>[];

        const message =
            'Первая строка\nВторая строка **важно** и `cmd`\n- Пункт A\n* Пункт B\n1. Шаг 1\n> Цитата с <i>тегом</i>\n[Ссылка](https://helper.savt.by) [Плохая](javascript:alert(1))';

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownMessageText(
                text: message,
                textColor: botColor,
                fontSize: 18,
                linkColor: Colors.blue,
                onLinkTap: tappedUrls.add,
              ),
            ),
          ),
        );

        // Списки и инлайн-код рендерятся
        expect(find.text('•'), findsNWidgets(2));
        expect(find.text('1.'), findsOneWidget);
        expect(find.text('cmd'), findsOneWidget);

        // Цитата выделена левой полоской (Border.left width == 3)
        final quoteContainer = tester.widgetList<Container>(find.byType(Container)).where((c) {
          final dec = c.decoration;
          return dec is BoxDecoration && dec.border is Border && (dec.border as Border).left.width == 3;
        });
        expect(quoteContainer.isNotEmpty, isTrue);

        // Сырой HTML не интерпретируется, а остаётся текстом; мягкий перенос сохранён
        final richTexts = tester.widgetList<RichText>(find.byType(RichText)).toList();
        final plainJoined =
            richTexts.map((r) => r.text.toPlainText()).join('\n');
        expect(plainJoined, contains('Первая строка\nВторая строка'));
        expect(plainJoined, contains('<i>тегом</i>'));

        // Проверяются bot_text_color и font_size
        final codeText = tester.widget<Text>(find.text('cmd'));
        expect(codeText.style?.color, equals(botColor));
        expect(codeText.style?.fontSize, equals(17)); // fontSize - 1 for inline code
      },
    );

    testWidgets(
      'Renders Markdown formatting identically for operator and own message colors',
      (tester) async {
        const operatorColor = Colors.black87;
        const operatorMsg = '**Оператор:** выполните `reset`\n> После сброса подождите 5 сек';

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: MarkdownMessageText(
                text: operatorMsg,
                textColor: operatorColor,
                fontSize: 15,
                linkColor: Color(0xFF054582),
              ),
            ),
          ),
        );

        expect(find.text('reset'), findsOneWidget);
        final richTexts = tester.widgetList<RichText>(find.byType(RichText)).toList();
        final joined = richTexts.map((r) => r.text.toPlainText()).join('\n');
        expect(joined, contains('Оператор:'));
        expect(joined, contains('После сброса подождите 5 сек'));

        final quoteContainer = tester.widgetList<Container>(find.byType(Container)).where((c) {
          final dec = c.decoration;
          return dec is BoxDecoration && dec.border is Border && (dec.border as Border).left.width == 3;
        });
        expect(quoteContainer.isNotEmpty, isTrue);
      },
    );
  });
}
