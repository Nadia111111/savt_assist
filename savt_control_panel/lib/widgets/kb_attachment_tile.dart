import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:open_file/open_file.dart';
import '../main.dart';
import '../services/download_manager.dart';
import '../services/file_save_helper.dart';
import '../utils/app_notifications.dart';
import 'document_action_button.dart';

/// Плитка вложения статьи Базы знаний с очередью загрузки и кнопкой состояния,
/// унифицированной с экранами документов «Мои проекты».
class KbAttachmentTile extends StatelessWidget {
  final int articleId;
  final Map<String, dynamic> attachment;
  final Set<String> downloadedFileNames;
  final void Function(String fileName) onFileDownloaded;

  const KbAttachmentTile({
    super.key,
    required this.articleId,
    required this.attachment,
    required this.downloadedFileNames,
    required this.onFileDownloaded,
  });

  static Future<void> openDownloadedFile(
    BuildContext context,
    String fileName,
  ) async {
    final localPath = await FileSaveHelper.getLocalFilePath(fileName);
    if (localPath != null) {
      final result = await OpenFile.open(localPath);
      if (result.type != ResultType.done && context.mounted) {
        AppNotifications.show(
          context,
          'Не удалось открыть файл: ${result.message}',
        );
      }
    } else if (context.mounted) {
      AppNotifications.show(context, 'Файл не найден на устройстве');
    }
  }

  Future<void> _startDownload(
    BuildContext context,
    int attId,
    String taskKey,
    String fileName,
  ) async {
    if (await FileSaveHelper.isFileDownloaded(fileName)) {
      onFileDownloaded(fileName);
      if (context.mounted) {
        await openDownloadedFile(context, fileName);
      }
      return;
    }

    if (!context.mounted) return;
    if (DownloadManager.instance.isKeyDownloading(taskKey)) return;

    await DownloadManager.instance.startDownload(
      context: context,
      docId: attId,
      taskKey: taskKey,
      fileName: fileName,
      downloadAction: (cancelToken, onProgress) {
        return knowledgeService.downloadKbAttachmentBytes(
          articleId,
          attId,
          cancelToken: cancelToken,
          onProgress: onProgress,
        );
      },
      onCompleted: (savePath) async {
        if (!kIsWeb) {
          onFileDownloaded(fileName);
        }
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final rawAttId = attachment['id'];
    final attId = rawAttId is num
        ? rawAttId.toInt()
        : (int.tryParse(rawAttId?.toString() ?? '') ?? 0);
    final attTitle = (attachment['title'] ?? 'Вложение').toString();
    final fileUrl = (attachment['file_url'] ?? attachment['url'])?.toString();
    final fileName = FileSaveHelper.ensureExtension(attTitle, fileUrl);
    final taskKey = 'kb_${articleId}_$attId';

    return ValueListenableBuilder<List<DownloadTask>>(
      valueListenable: DownloadManager.instance.tasksNotifier,
      builder: (context, _, __) {
        final isDownloaded = downloadedFileNames.contains(fileName);
        final isDownloading = DownloadManager.instance.isKeyDownloading(taskKey);
        final isQueued = DownloadManager.instance.isKeyQueued(taskKey);
        final currentTask = DownloadManager.instance.currentTaskNotifier.value;
        final taskProgress = (isDownloading &&
                currentTask != null &&
                currentTask.taskKey == taskKey)
            ? currentTask.progress
            : null;

        return Material(
          color: theme.colorScheme.surface,
          child: ListTile(
            title: Text(attTitle),
            onTap: (isDownloaded && !kIsWeb)
                ? () => openDownloadedFile(context, fileName)
                : (isDownloading || isQueued)
                    ? () => DownloadManager.instance.expand()
                    : () => _startDownload(context, attId, taskKey, fileName),
            trailing: DocumentActionButton(
              hasAccess: true,
              isDownloaded: isDownloaded && !kIsWeb,
              isDownloading: isDownloading,
              isQueued: isQueued,
              progress: taskProgress,
              onDownload: () =>
                  _startDownload(context, attId, taskKey, fileName),
              onOpen: () => openDownloadedFile(context, fileName),
              onShowQueue: () => DownloadManager.instance.expand(),
            ),
          ),
        );
      },
    );
  }
}
