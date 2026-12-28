import 'package:flutter/services.dart';
import 'package:flutter/material.dart';

import '../../models/media_item.dart';
import '../home/home_sheet.dart';

/// Chapter numbers refer to positions in the current reading order.
Future<List<Chapter>?> showAudioChapterPicker(
  BuildContext context, {
  required List<Chapter> chapters,
  required Set<String> downloaded,
}) => showModalBottomSheet<List<Chapter>>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  backgroundColor: Colors.transparent,
  builder: (_) =>
      _AudioChapterPicker(chapters: chapters, downloaded: downloaded),
);

class _AudioChapterPicker extends StatefulWidget {
  const _AudioChapterPicker({required this.chapters, required this.downloaded});

  final List<Chapter> chapters;
  final Set<String> downloaded;

  @override
  State<_AudioChapterPicker> createState() => _AudioChapterPickerState();
}

class _AudioChapterPickerState extends State<_AudioChapterPicker> {
  final _selected = <String>{};
  final _scroll = ScrollController();
  int? _first;
  int? _last;
  String? _hint;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _addRange(double rowHeight) {
    final start = _first;
    final end = _last;
    final total = widget.chapters.length;
    if (start == null ||
        end == null ||
        start < 1 ||
        end < start ||
        end > total) {
      setState(() => _hint = '请输入 1 至 $total 的序号，起始章不能大于结束章');
      return;
    }
    FocusScope.of(context).unfocus();
    final available = widget.chapters
        .getRange(start - 1, end)
        .map((chapter) => chapter.itemId)
        .where((id) => !widget.downloaded.contains(id));
    setState(() {
      _selected.addAll(available);
      _hint = available.isEmpty ? '这段范围内的音频已全部下载' : null;
    });
    if (_scroll.hasClients) {
      _scroll.jumpTo(
        ((start - 1) * rowHeight).clamp(0.0, _scroll.position.maxScrollExtent),
      );
    }
  }

  void _confirm() {
    // Keep catalogue order even when the user ticks items out of sequence.
    final ids = _selected.toSet();
    Navigator.pop(context, [
      for (final chapter in widget.chapters)
        if (ids.remove(chapter.itemId)) chapter,
    ]);
  }

  Widget _field(String label, ValueChanged<int?> onChanged) => Expanded(
    child: TextField(
      decoration: InputDecoration(
        labelText: label,
        isDense: true,
        border: const OutlineInputBorder(),
      ),
      keyboardType: TextInputType.number,
      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
      onChanged: (text) => onChanged(int.tryParse(text)),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final rowHeight = 36 + MediaQuery.textScalerOf(context).scale(24);
    return HomeSheetFrame(
      title: '自定义选章',
      maxHeightFactor: 0.92,
      children: [
        Text(
          '共 ${widget.chapters.length} 章，按当前目录序号选择，自动跳过已下载章节。',
          style: theme.textTheme.bodySmall,
        ),
        const SizedBox(height: 16),
        Row(
          children: [
            _field('起始章', (value) => _first = value),
            const SizedBox(width: 8),
            _field('结束章', (value) => _last = value),
            const SizedBox(width: 8),
            OutlinedButton(
              onPressed: () => _addRange(rowHeight),
              child: const Text('加入选择'),
            ),
          ],
        ),
        if (_hint != null) Text(_hint!, style: theme.textTheme.bodySmall),
        const SizedBox(height: 8),
        SizedBox(
          height: (MediaQuery.sizeOf(context).height * 0.42).clamp(
            120.0,
            440.0,
          ),
          child: Scrollbar(
            controller: _scroll,
            child: ListView.builder(
              controller: _scroll,
              itemExtent: rowHeight,
              itemCount: widget.chapters.length,
              itemBuilder: (context, index) {
                final chapter = widget.chapters[index];
                final id = chapter.itemId;
                final saved = widget.downloaded.contains(id);
                return CheckboxListTile(
                  key: ValueKey('audio_pick_$index'),
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  controlAffinity: ListTileControlAffinity.leading,
                  value: _selected.contains(id),
                  title: Text(
                    '${index + 1}.  ${chapter.title}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  secondary: saved ? const Text('已下载') : null,
                  onChanged: saved
                      ? null
                      : (value) => setState(() {
                          if (value == true) {
                            _selected.add(id);
                          } else {
                            _selected.remove(id);
                          }
                        }),
                );
              },
            ),
          ),
        ),
        const Divider(),
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            TextButton(
              onPressed: _selected.isEmpty
                  ? null
                  : () => setState(_selected.clear),
              child: const Text('清空选择'),
            ),
            FilledButton(
              key: const Key('audio_pick_confirm'),
              onPressed: _selected.isEmpty ? null : _confirm,
              child: Text('下载 ${_selected.length} 章'),
            ),
          ],
        ),
      ],
    );
  }
}
