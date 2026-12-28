import 'package:flutter/material.dart';

import '../../services/reader_underline_store.dart';

@immutable
class ReaderUnderlineDraft {
  const ReaderUnderlineDraft({required this.color, required this.note});

  /// Null follows the current reader theme.
  final int? color;
  final String note;
}

Future<void> saveReaderUnderlineEdit(
  ReaderUnderlineStore store,
  Object record,
  ReaderUnderlineDraft result,
) async {
  if (record case ReaderUnderline mark) {
    await store.updateParagraph(
      ReaderUnderline(
        bookId: mark.bookId,
        chapterId: mark.chapterId,
        paraIndex: mark.paraIndex,
        blockIndex: mark.blockIndex,
        text: mark.text,
        createdAt: mark.createdAt,
        color: result.color,
        note: result.note,
      ),
    );
  } else if (record case ReaderRangeUnderline mark) {
    await store.updateRange(
      ReaderRangeUnderline(
        bookId: mark.bookId,
        chapterId: mark.chapterId,
        start: mark.start,
        end: mark.end,
        text: mark.text,
        createdAt: mark.createdAt,
        color: result.color,
        note: result.note,
        dashed: mark.dashed,
        deletion: mark.deletion,
        payload: mark.payload,
      ),
    );
  }
}

Future<ReaderUnderlineDraft?> showReaderUnderlineEditor(
  BuildContext context, {
  required int? color,
  required String note,
  bool focusNote = false,
}) => showDialog<ReaderUnderlineDraft>(
  context: context,
  builder: (_) =>
      _ReaderUnderlineEditor(color: color, note: note, focusNote: focusNote),
);

class _ReaderUnderlineEditor extends StatefulWidget {
  const _ReaderUnderlineEditor({
    required this.color,
    required this.note,
    required this.focusNote,
  });
  final bool focusNote;

  final int? color;
  final String note;

  @override
  State<_ReaderUnderlineEditor> createState() => _ReaderUnderlineEditorState();
}

class _ReaderUnderlineEditorState extends State<_ReaderUnderlineEditor> {
  static const _colors = <(String, int)>[
    ('红色', 0xffe53935),
    ('橙色', 0xfffb8c00),
    ('黄色', 0xfffdd835),
    ('绿色', 0xff43a047),
    ('蓝色', 0xff1e88e5),
    ('紫色', 0xff8e24aa),
  ];

  late int? _color = widget.color;
  late final _noteController = TextEditingController(text: widget.note);

  @override
  void dispose() {
    _noteController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final customColor =
        _color != null && !_colors.any((option) => option.$2 == _color);
    final options = <(String, int?)>[
      ('跟随主题', null),
      for (final (label, value) in _colors) (label, value),
      if (customColor) ('当前颜色', _color),
    ];
    return AlertDialog(
      title: Text(widget.focusNote ? '编辑笔记' : '编辑划线'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('颜色'),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final (label, value) in options)
                  Semantics(
                    button: true,
                    selected: _color == value,
                    label: label,
                    child: Tooltip(
                      message: label,
                      child: InkWell(
                        key: ValueKey(
                          'reader-underline-color-${value ?? 'theme'}',
                        ),
                        customBorder: const CircleBorder(),
                        onTap: () => setState(() => _color = value),
                        child: Container(
                          width: 40,
                          height: 40,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: value == null
                                ? Theme.of(
                                    context,
                                  ).colorScheme.surfaceContainerHighest
                                : Color(value),
                            border: Border.all(
                              color: _color == value
                                  ? Theme.of(context).colorScheme.primary
                                  : Theme.of(
                                      context,
                                    ).colorScheme.outlineVariant,
                              width: _color == value ? 3 : 1,
                            ),
                          ),
                          child: value == null
                              ? const Center(
                                  child: Icon(Icons.auto_awesome, size: 17),
                                )
                              : _color == value
                              ? Icon(
                                  Icons.check,
                                  color: value == 0xfffdd835
                                      ? Colors.black
                                      : Colors.white,
                                )
                              : null,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 18),
            TextField(
              key: const ValueKey('reader-underline-note'),
              autofocus: widget.focusNote,
              controller: _noteController,
              minLines: 3,
              maxLines: 6,
              maxLength: 2000,
              decoration: const InputDecoration(
                labelText: '备注',
                hintText: '写下这条划线的想法',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const ValueKey('reader-underline-save'),
          onPressed: () => Navigator.pop(
            context,
            ReaderUnderlineDraft(color: _color, note: _noteController.text),
          ),
          child: const Text('保存'),
        ),
      ],
    );
  }
}
