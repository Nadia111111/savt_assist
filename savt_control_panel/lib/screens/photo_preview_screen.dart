import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../widgets/bottom_nav_bar.dart';
import 'image_editor_screen.dart';

class PhotoSendResult {
  final Uint8List bytes;
  final String fileName;
  final bool isEdited;
  final bool compress;
  final String caption;

  const PhotoSendResult({
    required this.bytes,
    required this.fileName,
    required this.isEdited,
    required this.compress,
    required this.caption,
  });
}

/// Экран предпросмотра фото в стиле Telegram/WhatsApp перед отправкой в чат.
/// Позволяет ввести подпись/вопрос, выбрать качество («Сжатое» / «Исходное»)
/// и при желании открыть графический редактор. Нажатие «Назад» отменяет отправку.
class PhotoPreviewScreen extends StatefulWidget {
  final Uint8List initialBytes;
  final String fileName;
  final String initialCaption;
  final bool initialCompress;

  const PhotoPreviewScreen({
    super.key,
    required this.initialBytes,
    required this.fileName,
    this.initialCaption = '',
    this.initialCompress = true,
  });

  @override
  State<PhotoPreviewScreen> createState() => _PhotoPreviewScreenState();
}

class _PhotoPreviewScreenState extends State<PhotoPreviewScreen> {
  late Uint8List _currentBytes;
  bool _isEdited = false;
  late bool _compress;
  late final TextEditingController _captionController;
  final FocusNode _captionFocusNode = FocusNode();

  @override
  void initState() {
    super.initState();
    _currentBytes = widget.initialBytes;
    _compress = widget.initialCompress;
    _captionController = TextEditingController(text: widget.initialCaption);
    AppNavState.instance.pushConfig(
      id: this,
      showBottomBar: false,
    );
  }

  @override
  void dispose() {
    AppNavState.instance.removeConfig(this);
    _captionFocusNode.dispose();
    _captionController.dispose();
    super.dispose();
  }

  Future<void> _openEditor() async {
    _captionFocusNode.unfocus();
    FocusManager.instance.primaryFocus?.unfocus();
    SystemChannels.textInput
        .invokeMethod<void>('TextInput.hide')
        .catchError((_) {});

    final edited = await Navigator.push<Uint8List>(
      context,
      MaterialPageRoute(
        builder: (_) => ImageEditorScreen(imageBytes: _currentBytes),
      ),
    );
    if (edited != null && mounted) {
      setState(() {
        _currentBytes = edited;
        _isEdited = true;
      });
    }
  }

  void _confirmSend() {
    AppNavState.instance.removeConfig(this);
    final name = _isEdited
        ? 'edited_${DateTime.now().millisecondsSinceEpoch}.png'
        : widget.fileName;
    Navigator.pop(
      context,
      PhotoSendResult(
        bytes: _currentBytes,
        fileName: name,
        isEdited: _isEdited,
        compress: _compress,
        caption: _captionController.text.trim(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_new, color: Colors.white),
          tooltip: 'Отменить',
          onPressed: () {
            AppNavState.instance.removeConfig(this);
            Navigator.pop(context, null);
          },
        ),
        title: const Text(
          'Отправка фото',
          style: TextStyle(color: Colors.white, fontSize: 17),
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.brush_outlined, color: Colors.white),
            tooltip: 'Редактировать',
            onPressed: _openEditor,
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: Center(
                child: InteractiveViewer(
                  minScale: 0.8,
                  maxScale: 4.0,
                  child: Image.memory(
                    _currentBytes,
                    fit: BoxFit.contain,
                  ),
                ),
              ),
            ),
            Container(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
              decoration: BoxDecoration(
                color: const Color(0xFF111827),
                border: Border(
                  top: BorderSide(
                    color: Colors.white.withValues(alpha: 0.1),
                  ),
                ),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      _QualityChip(
                        label: 'Сжатое (быстро)',
                        icon: Icons.compress,
                        selected: _compress,
                        onTap: () => setState(() => _compress = true),
                      ),
                      const SizedBox(width: 8),
                      _QualityChip(
                        label: 'Исходное',
                        icon: Icons.hd_outlined,
                        selected: !_compress,
                        onTap: () => setState(() => _compress = false),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _captionController,
                          focusNode: _captionFocusNode,
                          autofocus: false,
                          minLines: 1,
                          maxLines: 4,
                          maxLength: 4000,
                          buildCounter: (_,
                                  {required currentLength,
                                  required isFocused,
                                  maxLength}) =>
                              null,
                          style: const TextStyle(color: Colors.white),
                          textInputAction: TextInputAction.send,
                          onSubmitted: (_) => _confirmSend(),
                          decoration: InputDecoration(
                            hintText: 'Добавить подпись или вопрос...',
                            hintStyle: TextStyle(
                              color: Colors.white.withValues(alpha: 0.6),
                              fontSize: 14,
                            ),
                            filled: true,
                            fillColor: Colors.white.withValues(alpha: 0.1),
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 10,
                            ),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(22),
                              borderSide: BorderSide.none,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      SizedBox(
                        width: 46,
                        height: 46,
                        child: ElevatedButton(
                          onPressed: _confirmSend,
                          style: ElevatedButton.styleFrom(
                            padding: EdgeInsets.zero,
                            backgroundColor: theme.colorScheme.primary,
                            foregroundColor: Colors.white,
                            shape: const CircleBorder(),
                          ),
                          child: const Icon(Icons.send_rounded, size: 22),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _QualityChip extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  const _QualityChip({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    return InkWell(
      borderRadius: BorderRadius.circular(18),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: selected
              ? primary.withValues(alpha: 0.28)
              : Colors.white.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: selected ? primary : Colors.white.withValues(alpha: 0.2),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 15, color: selected ? Colors.white : Colors.white70),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                color: selected ? Colors.white : Colors.white70,
                fontSize: 12,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
