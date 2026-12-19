import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import '../main.dart';
import '../models/project.dart';
import '../screens/qr_scanner_screen.dart';
import '../services/cabinet_service.dart';
import '../services/offline_service.dart';
import '../services/upload_service.dart';
import '../theme/app_colors.dart';
import '../utils/app_notifications.dart';

/// Открывает форму отправки заявки на добавление ШУ по фото таблички (`POST /cabinets/add-by-photo`).
Future<bool> showAddCabinetRequestSheet(
  BuildContext context, {
  int? initialProjectId,
  String? initialProjectName,
  List<Project>? projects,
  VoidCallback? onSubmitted,
}) async {
  if (tokenStorage.isGuestMode) {
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Требуется вход'),
        content: const Text(
          'Заявка на добавление шкафа по фото доступна только авторизованным пользователям.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Закрыть'),
          ),
          ElevatedButton(
            onPressed: () {
              Navigator.pop(ctx);
              Navigator.pushNamed(context, '/auth');
            },
            child: const Text('Войти'),
          ),
        ],
      ),
    );
    return false;
  }

  final res = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    builder: (_) => _AddCabinetRequestSheet(
      initialProjectId: initialProjectId,
      initialProjectName: initialProjectName,
      initialProjects: projects,
      onSubmitted: onSubmitted,
    ),
  );
  return res == true;
}

class _AddCabinetRequestSheet extends StatefulWidget {
  final int? initialProjectId;
  final String? initialProjectName;
  final List<Project>? initialProjects;
  final VoidCallback? onSubmitted;

  const _AddCabinetRequestSheet({
    this.initialProjectId,
    this.initialProjectName,
    this.initialProjects,
    this.onSubmitted,
  });

  @override
  State<_AddCabinetRequestSheet> createState() =>
      _AddCabinetRequestSheetState();
}

class _AddCabinetRequestSheetState extends State<_AddCabinetRequestSheet> {
  final TextEditingController _commentController = TextEditingController();
  final ImagePicker _picker = ImagePicker();

  List<Project> _projects = [];
  bool _loadingProjects = false;
  int? _selectedProjectId;
  String? _selectedProjectName;

  XFile? _pickedFile;
  Uint8List? _photoBytes;
  String? _uploadedPhotoUrl;

  Map<String, dynamic>? _pendingRequest;
  bool _isSubmitting = false;
  String _submitStage = '';
  String? _error;

  @override
  void initState() {
    super.initState();
    _selectedProjectId = widget.initialProjectId;
    _selectedProjectName = widget.initialProjectName;
    _initSheetState();
  }

  @override
  void dispose() {
    _commentController.dispose();
    super.dispose();
  }

  Future<void> _initSheetState() async {
    final pending = await cabinetService.getPendingCabinetAddRequest();
    if (mounted) {
      setState(() => _pendingRequest = pending);
    }

    if (widget.initialProjectId != null) {
      return;
    }

    if (widget.initialProjects != null && widget.initialProjects!.isNotEmpty) {
      if (mounted) {
        setState(() {
          _projects = List<Project>.from(widget.initialProjects!);
          _selectedProjectId = _projects.first.projectId;
          _selectedProjectName = _projects.first.name;
        });
      }
      return;
    }

    setState(() => _loadingProjects = true);
    try {
      final fetched = await cabinetService.getUserProjects(forceRefresh: true);
      if (mounted) {
        setState(() {
          _projects = fetched;
          if (_projects.isNotEmpty) {
            _selectedProjectId ??= _projects.first.projectId;
            _selectedProjectName ??= _projects.first.name;
          }
          _loadingProjects = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() => _loadingProjects = false);
      }
    }
  }

  Future<void> _pickPhoto(ImageSource source) async {
    try {
      final file = await _picker.pickImage(source: source);
      if (file == null) return;

      final fileName = file.name.isNotEmpty ? file.name : file.path;
      if (fileName.contains('.') &&
          !UploadService.isSupportedPhotoName(fileName)) {
        setState(() {
          _error =
              'Неподдерживаемый формат фото. Выберите JPG, PNG, WEBP, GIF, BMP, HEIC или AVIF';
        });
        return;
      }

      final bytes = await file.readAsBytes();
      if (bytes.length > UploadService.maxFileSizeBytes) {
        setState(() {
          _error = 'Размер фото не должен превышать 30 МБ';
        });
        return;
      }

      if (mounted) {
        setState(() {
          _pickedFile = file;
          _photoBytes = bytes;
          _uploadedPhotoUrl = null;
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = 'Не удалось выбрать фото: $e';
        });
      }
    }
  }

  Future<void> _submit() async {
    final projectId = _selectedProjectId;
    if (projectId == null || projectId <= 0) {
      setState(() => _error = 'Выберите объект для добавления шкафа');
      return;
    }
    if (_pickedFile == null) {
      setState(() => _error = 'Прикрепите фото таблички шкафа');
      return;
    }

    FocusScope.of(context).unfocus();
    final trimmedComment = _commentController.text.trim();
    final String? commentToSend =
        trimmedComment.isEmpty ? null : trimmedComment;

    if (!OfflineService().isOnline) {
      await _queueOffline(projectId, commentToSend);
      return;
    }

    setState(() {
      _isSubmitting = true;
      _submitStage = 'Загрузка фото...';
      _error = null;
    });

    try {
      final photoUrl = _uploadedPhotoUrl ??
          await uploadService.uploadPickedPhoto(_pickedFile!);
      if (!mounted) return;
      _uploadedPhotoUrl = photoUrl;

      setState(() => _submitStage = 'Отправка заявки...');
      final result = await cabinetService.addCabinetByPhoto(
        projectId: projectId,
        photoUrl: photoUrl,
        userComment: commentToSend,
        projectName: _selectedProjectName,
      );

      if (!mounted) return;
      final reqId = result['request_id'];
      final serverMsg = result['message']?.toString().trim();
      final displayMsg = (serverMsg != null && serverMsg.isNotEmpty)
          ? (reqId != null ? '$serverMsg (№$reqId)' : serverMsg)
          : 'Заявка отправлена на рассмотрение';

      AppNotifications.show(context, displayMsg);
      widget.onSubmitted?.call();
      Navigator.pop(context, true);
    } on CabinetAddRequestException catch (e) {
      if (!mounted) return;
      if (e.statusCode == 409) {
        final pending = await cabinetService.getPendingCabinetAddRequest();
        if (!mounted) return;
        setState(() {
          _pendingRequest = pending;
          _error = e.message;
        });
      } else {
        if (e.statusCode == 422 &&
            e.message.toLowerCase().contains('ссылк')) {
          _uploadedPhotoUrl = null;
        }
        setState(() => _error = e.message);
      }
    } catch (e) {
      if (!mounted) return;
      final errText = e.toString();
      if (!kIsWeb &&
          (errText.contains('интернет') ||
              errText.contains('подключиться') ||
              errText.contains('недоступен'))) {
        await _queueOffline(projectId, commentToSend);
        return;
      }
      setState(() => _error = errText);
    } finally {
      if (mounted) {
        setState(() {
          _isSubmitting = false;
          _submitStage = '';
        });
      }
    }
  }

  Future<void> _queueOffline(int projectId, String? comment) async {
    if (kIsWeb && _uploadedPhotoUrl == null) {
      setState(() {
        _error = 'Нет подключения к интернету. Повторите отправку онлайн.';
        _isSubmitting = false;
        _submitStage = '';
      });
      return;
    }

    OfflineService().addCabinetAddRequestToQueue(
      projectId: projectId,
      photoUrl: _uploadedPhotoUrl,
      localFilePath: !kIsWeb ? _pickedFile?.path : null,
      userComment: comment,
      projectName: _selectedProjectName,
    );
    await cabinetService.savePendingCabinetAddRequest(
      projectId: projectId,
      projectName: _selectedProjectName,
    );
    if (!mounted) return;
    AppNotifications.show(
      context,
      'Нет сети — заявка сохранена в очередь и отправится автоматически.',
    );
    widget.onSubmitted?.call();
    Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    final hasNoProjects = widget.initialProjectId == null &&
        !_loadingProjects &&
        _projects.isEmpty;

    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: Center(
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 540),
          child: Container(
            margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
            decoration: BoxDecoration(
              color: theme.colorScheme.surface,
              borderRadius: BorderRadius.circular(24),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.2),
                  blurRadius: 24,
                  offset: const Offset(0, 8),
                ),
              ],
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: Container(
                      width: 40,
                      height: 4,
                      margin: const EdgeInsets.only(bottom: 14),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.outline.withValues(alpha: 0.4),
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                  ),
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color:
                              theme.colorScheme.primary.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Icon(
                          Icons.add_a_photo_outlined,
                          color: theme.colorScheme.primary,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Заявка на добавление ШУ',
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            Text(
                              'По фото заводской таблички шкафа',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        onPressed:
                            _isSubmitting ? null : () => Navigator.pop(context),
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  if (_pendingRequest != null) ...[
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: AppColors.warning.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: AppColors.warning.withValues(alpha: 0.4),
                        ),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Icon(Icons.hourglass_top_rounded,
                              color: AppColors.warning, size: 18),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'У вас уже может быть необработанная заявка${_pendingRequest!['request_id'] != null ? ' (№${_pendingRequest!['request_id']})' : ''}. Одновременно допускается только одна заявка на рассмотрении.',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurface,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                  ],
                  if (_loadingProjects) ...[
                    const LinearProgressIndicator(),
                    const SizedBox(height: 12),
                  ] else if (hasNoProjects) ...[
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.surfaceContainerHighest
                            .withValues(alpha: 0.5),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Вы пока не состоите ни в одном проекте',
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            'Подать заявку по фото можно только внутри своего проекта. Сейчас вы можете добавить проект или шкаф через QR-код.',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: 12),
                          SizedBox(
                            width: double.infinity,
                            child: ElevatedButton.icon(
                              onPressed: () {
                                Navigator.pop(context, false);
                                Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                    builder: (_) => const QRScannerScreen(
                                      initialTarget: ScannerTarget.cabinet,
                                    ),
                                  ),
                                );
                              },
                              icon: const Icon(Icons.qr_code_scanner),
                              label: const Text('Открыть QR-сканер'),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ] else ...[
                    if (widget.initialProjectId != null) ...[
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 14, vertical: 12),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.surfaceContainerHighest
                              .withValues(alpha: 0.45),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Row(
                          children: [
                            Icon(Icons.folder_outlined,
                                size: 18, color: theme.colorScheme.primary),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                _selectedProjectName?.isNotEmpty == true
                                    ? _selectedProjectName!
                                    : 'Объект #${widget.initialProjectId}',
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ] else ...[
                      DropdownButtonFormField<int>(
                        initialValue: _selectedProjectId,
                        isExpanded: true,
                        decoration: InputDecoration(
                          labelText: 'Объект (проект)',
                          prefixIcon: const Icon(Icons.folder_outlined),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                        items: _projects
                            .map(
                              (p) => DropdownMenuItem<int>(
                                value: p.projectId,
                                child: Text(
                                  p.name,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            )
                            .toList(),
                        onChanged: _isSubmitting
                            ? null
                            : (val) {
                                final proj = _projects.firstWhere(
                                  (p) => p.projectId == val,
                                  orElse: () => _projects.first,
                                );
                                setState(() {
                                  _selectedProjectId = val;
                                  _selectedProjectName = proj.name;
                                });
                              },
                      ),
                    ],
                    const SizedBox(height: 14),
                    Container(
                      height: 168,
                      decoration: BoxDecoration(
                        color: theme.colorScheme.surfaceContainerHighest
                            .withValues(alpha: 0.4),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(
                          color: _photoBytes != null
                              ? theme.colorScheme.primary.withValues(alpha: 0.4)
                              : theme.colorScheme.outline.withValues(alpha: 0.3),
                        ),
                      ),
                      child: _photoBytes != null
                          ? Stack(
                              fit: StackFit.expand,
                              children: [
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(15),
                                  child: Image.memory(
                                    _photoBytes!,
                                    fit: BoxFit.cover,
                                  ),
                                ),
                                Positioned(
                                  top: 8,
                                  right: 8,
                                  child: CircleAvatar(
                                    radius: 16,
                                    backgroundColor:
                                        Colors.black.withValues(alpha: 0.6),
                                    child: IconButton(
                                      padding: EdgeInsets.zero,
                                      icon: const Icon(Icons.close,
                                          size: 16, color: Colors.white),
                                      onPressed: _isSubmitting
                                          ? null
                                          : () {
                                              setState(() {
                                                _pickedFile = null;
                                                _photoBytes = null;
                                                _uploadedPhotoUrl = null;
                                              });
                                            },
                                    ),
                                  ),
                                ),
                              ],
                            )
                          : Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(
                                  Icons.photo_camera_back_outlined,
                                  size: 38,
                                  color: theme.colorScheme.primary
                                      .withValues(alpha: 0.7),
                                ),
                                const SizedBox(height: 8),
                                Text(
                                  'Сфотографируйте табличку шкафа',
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  'JPG, PNG, WEBP, HEIC и др. • до 30 МБ',
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: _isSubmitting
                                ? null
                                : () => _pickPhoto(ImageSource.camera),
                            icon: const Icon(Icons.camera_alt_outlined, size: 18),
                            label: const Text('Камера'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: _isSubmitting
                                ? null
                                : () => _pickPhoto(ImageSource.gallery),
                            icon: const Icon(Icons.photo_library_outlined,
                                size: 18),
                            label: const Text('Галерея'),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _commentController,
                      enabled: !_isSubmitting,
                      maxLength: 1000,
                      maxLines: 3,
                      minLines: 2,
                      decoration: InputDecoration(
                        labelText: 'Комментарий (необязательно)',
                        hintText: 'Например: Шкаф в цехе 3, возле ворот',
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                    ),
                    if (_error != null && _error!.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.error.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          _error!,
                          style: TextStyle(
                            color: theme.colorScheme.error,
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(height: 14),
                    SizedBox(
                      height: 48,
                      child: ElevatedButton.icon(
                        onPressed: _isSubmitting ? null : _submit,
                        icon: _isSubmitting
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              )
                            : const Icon(Icons.send_rounded),
                        label: Text(
                          _isSubmitting
                              ? (_submitStage.isNotEmpty
                                  ? _submitStage
                                  : 'Отправка...')
                              : 'Отправить заявку',
                        ),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: theme.colorScheme.primary,
                          foregroundColor: Colors.white,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
