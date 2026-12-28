import 'package:flutter/material.dart';

import '../services/cached_library.dart';
import '../services/download_manager.dart';
import '../widgets/settings/settings_widgets.dart';
import 'library_cached_view.dart';

/// Unified download manager and offline cache inventory for novels, comics,
/// audio, and video downloads.
class CachedLibraryPage extends StatefulWidget {
  const CachedLibraryPage({super.key, this.library, this.downloadManager});

  final CachedLibrary? library;
  final DownloadManager? downloadManager;

  @override
  State<CachedLibraryPage> createState() => _CachedLibraryPageState();
}

class _CachedLibraryPageState extends State<CachedLibraryPage> {
  late final CachedLibrary _library = widget.library ?? CachedLibrary();

  @override
  Widget build(BuildContext context) => SettingsScaffold(
    title: '下载管理',
    body: LibraryCachedView(
      library: _library,
      downloadManager: widget.downloadManager,
    ),
  );
}
