import 'package:flutter/material.dart';

/// 详情页「整本下载」确认弹窗。
///
/// 返回 `null` 表示取消；返回 `true`/`false` 表示确认下载及是否同时下载插图。
Future<bool?> showDetailDownloadConfirmDialog(
  BuildContext context, {
  required int chapterCount,
  required String chapterUnit,
  required bool showIllustrationOption,
  required bool initialIncludeIllustrations,
}) {
  var includeIllustrations =
      showIllustrationOption && initialIncludeIllustrations;
  return showDialog<bool>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (dialogContext, setDialogState) => AlertDialog(
        key: const Key('detail_download_confirm_dialog'),
        scrollable: true,
        title: const Text('整本下载'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('将缓存全部 $chapterCount$chapterUnit，下载后可离线阅读。'),
            if (showIllustrationOption) ...[
              const SizedBox(height: 8),
              CheckboxListTile(
                key: const Key('detail_download_include_illustrations'),
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                value: includeIllustrations,
                onChanged: (value) {
                  setDialogState(() {
                    includeIllustrations = value ?? false;
                  });
                },
                title: const Text('包含插图'),
                subtitle: const Text('保存正文和图片，可断网阅读'),
              ),
            ],
          ],
        ),
        actions: [
          TextButton(
            key: const Key('detail_download_confirm_cancel'),
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const Key('detail_download_confirm_submit'),
            onPressed: () => Navigator.pop(
              dialogContext,
              showIllustrationOption && includeIllustrations,
            ),
            child: const Text('开始下载'),
          ),
        ],
      ),
    ),
  );
}
