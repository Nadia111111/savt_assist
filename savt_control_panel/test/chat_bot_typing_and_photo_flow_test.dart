import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:control_panel/screens/photo_preview_screen.dart';
import 'package:control_panel/services/user_events_service.dart';
import 'package:control_panel/widgets/bot_typing_indicator.dart';

// Валидный прозрачный PNG 1x1 для теста виджета предпросмотра фото
const String _tinyPngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=';

void main() {
  group('BotTypingEvent parsing', () {
    test('Parses bot.typing active=true with sender_name', () {
      final parsed = BotTypingEvent.tryParse({
        'type': 'bot.typing',
        'chat_id': 123,
        'data': {
          'active': true,
          'sender_name': 'Ася',
        },
      });
      expect(parsed, isNotNull);
      expect(parsed!.chatId, equals(123));
      expect(parsed.active, isTrue);
      expect(parsed.senderName, equals('Ася'));
    });

    test('Defaults senderName to Ася and parses active=false', () {
      final parsed = BotTypingEvent.tryParse({
        'type': 'bot.typing',
        'chat_id': '45',
        'data': {
          'active': false,
        },
      });
      expect(parsed, isNotNull);
      expect(parsed!.chatId, equals(45));
      expect(parsed.active, isFalse);
      expect(parsed.senderName, equals('Ася'));
    });

    test('Ignores non bot.typing events', () {
      expect(
        BotTypingEvent.tryParse({'type': 'ping', 'chat_id': 1}),
        isNull,
      );
    });
  });

  group('BotTypingIndicator widget', () {
    testWidgets('Renders senderName думает… animation', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: BotTypingIndicator(senderName: 'Ася'),
          ),
        ),
      );
      expect(find.text('Ася думает…'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Ася думает…'), findsOneWidget);
    });
  });

  group('PhotoPreviewScreen workflow', () {
    testWidgets('Back button cancels preview and returns null', (tester) async {
      final pngBytes = Uint8List.fromList(base64Decode(_tinyPngBase64));
      PhotoSendResult? poppedResult = PhotoSendResult(
        bytes: Uint8List(0),
        fileName: 'marker',
        isEdited: false,
        compress: true,
        caption: 'marker',
      );
      bool routeFinished = false;

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () async {
                  poppedResult = await Navigator.push<PhotoSendResult>(
                    context,
                    MaterialPageRoute(
                      builder: (_) => PhotoPreviewScreen(
                        initialBytes: pngBytes,
                        fileName: 'cabinet.jpg',
                      ),
                    ),
                  );
                  routeFinished = true;
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(find.text('Отправка фото'), findsOneWidget);

      await tester.tap(find.byIcon(Icons.arrow_back_ios_new));
      await tester.pumpAndSettle();

      expect(routeFinished, isTrue);
      expect(poppedResult, isNull);
    });

    testWidgets('Confirm returns bytes, chosen quality, and caption',
        (tester) async {
      final pngBytes = Uint8List.fromList(base64Decode(_tinyPngBase64));
      PhotoSendResult? result;

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () async {
                  result = await Navigator.push<PhotoSendResult>(
                    context,
                    MaterialPageRoute(
                      builder: (_) => PhotoPreviewScreen(
                        initialBytes: pngBytes,
                        fileName: 'tag.jpg',
                      ),
                    ),
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Исходное'));
      await tester.enterText(
          find.byType(TextField), 'Какая ошибка на контроллере?');
      await tester.tap(find.byIcon(Icons.send_rounded));
      await tester.pumpAndSettle();

      expect(result, isNotNull);
      expect(result!.compress, isFalse);
      expect(result!.caption, equals('Какая ошибка на контроллере?'));
      expect(result!.bytes, equals(pngBytes));
      expect(result!.fileName, equals('tag.jpg'));
    });
  });
}
