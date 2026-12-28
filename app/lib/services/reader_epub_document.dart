import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import 'chapter_text_formatter.dart';
import 'imported_book_store.dart';

@immutable
class ReaderEpubSection {
  const ReaderEpubSection({
    required this.chapterId,
    required this.idref,
    required this.spineIndex,
    required this.path,
    required this.title,
    required this.mediaType,
    required this.sourceHash,
    required this.canonicalHash,
    required this.legacySource,
  });
  final String chapterId, idref, path, title, mediaType;
  final int spineIndex;
  final String sourceHash, canonicalHash;

  /// Old caches can omit local media; their source offsets are never rewritten.
  final bool legacySource;

  Map<String, dynamic> toJson() => {
    'chapterId': chapterId,
    'idref': idref,
    'spineIndex': spineIndex,
    'path': path,
    'title': title,
    'mediaType': mediaType,
    'sourceHash': sourceHash,
    'canonicalHash': canonicalHash,
    'legacySource': legacySource,
  };

  factory ReaderEpubSection.fromJson(Map data) => ReaderEpubSection(
    chapterId: data['chapterId'] as String,
    idref: data['idref'] as String,
    spineIndex: data['spineIndex'] as int,
    path: data['path'] as String,
    title: data['title'] as String,
    mediaType: data['mediaType'] as String,
    sourceHash: data['sourceHash'] as String,
    canonicalHash: data['canonicalHash'] as String,
    legacySource: data['legacySource'] as bool,
  );
}

/// Produced alongside canonical chapter caches by the single import parser.
class ParsedReaderEpubSection {
  const ParsedReaderEpubSection({
    required this.idref,
    required this.spineIndex,
    required this.path,
    required this.title,
    required this.mediaType,
    required this.sourceHash,
    required this.canonicalHash,
    required this.legacyCanonicalHash,
  });
  final String idref, path, title, mediaType, sourceHash, canonicalHash;
  final int spineIndex;
  final String? legacyCanonicalHash;

  Map<String, Object?> toTransfer() => {
    'idref': idref,
    'spineIndex': spineIndex,
    'path': path,
    'title': title,
    'mediaType': mediaType,
    'sourceHash': sourceHash,
    'canonicalHash': canonicalHash,
    'legacyCanonicalHash': legacyCanonicalHash,
  };
  factory ParsedReaderEpubSection.fromTransfer(Map data) =>
      ParsedReaderEpubSection(
        idref: data['idref'] as String,
        spineIndex: data['spineIndex'] as int,
        path: data['path'] as String,
        title: data['title'] as String,
        mediaType: data['mediaType'] as String,
        sourceHash: data['sourceHash'] as String,
        canonicalHash: data['canonicalHash'] as String,
        legacyCanonicalHash: data['legacyCanonicalHash'] as String?,
      );
}

class ParsedReaderEpubPublication {
  ParsedReaderEpubPublication({
    required this.sourceHash,
    required Map<String, Uint8List> resources,
    required List<ParsedReaderEpubSection> sections,
    List<ReaderEpubNavigationNode> navigation = const [],
  }) : resources = Map.unmodifiable(resources),
       sections = List.unmodifiable(sections),
       navigation = List.unmodifiable(navigation);
  final String sourceHash;
  final Map<String, Uint8List> resources;
  final List<ParsedReaderEpubSection> sections;
  final List<ReaderEpubNavigationNode> navigation;

  Map<String, Object?> toTransfer() => {
    'sourceHash': sourceHash,
    'resources': resources,
    'sections': sections.map((section) => section.toTransfer()).toList(),
    'navigation': navigation.map((entry) => entry.toJson()).toList(),
  };
  factory ParsedReaderEpubPublication.fromTransfer(Map data) =>
      ParsedReaderEpubPublication(
        sourceHash: data['sourceHash'] as String,
        resources: (data['resources'] as Map).cast<String, Uint8List>(),
        sections: [
          for (final section in data['sections'] as List)
            ParsedReaderEpubSection.fromTransfer(section as Map),
        ],
        navigation: [
          if (data['navigation'] is List)
            for (final entry in data['navigation'] as List)
              ReaderEpubNavigationNode.fromJson(entry as Map),
        ],
      );
}

/// A publisher-supplied navigation entry. The EPUB spine remains the source of
/// chapter identity and order; these nodes only point into those sections.
@immutable
class ReaderEpubNavigationNode {
  const ReaderEpubNavigationNode({
    required this.label,
    required this.children,
    this.sectionIndex,
    this.chapterId,
    this.fragment,
  });

  final String label;
  final int? sectionIndex;
  final String? chapterId;
  final String? fragment;
  final List<ReaderEpubNavigationNode> children;

  Map<String, Object?> toJson() => {
    'label': label,
    if (sectionIndex != null) 'sectionIndex': sectionIndex,
    if (chapterId != null) 'chapterId': chapterId,
    if (fragment != null) 'fragment': fragment,
    'children': children.map((entry) => entry.toJson()).toList(),
  };

  factory ReaderEpubNavigationNode.fromJson(Map data) =>
      ReaderEpubNavigationNode(
        label: data['label'] as String,
        sectionIndex: data['sectionIndex'] as int?,
        chapterId: data['chapterId'] as String?,
        fragment: data['fragment'] as String?,
        children: [
          for (final entry in (data['children'] as List? ?? const []))
            ReaderEpubNavigationNode.fromJson(entry as Map),
        ],
      );
}

@immutable
class ReaderEpubDocument {
  const ReaderEpubDocument({
    required this.bookId,
    required this.title,
    required this.directory,
    required this.sourceHash,
    required this.sections,
    this.navigation = const [],
  });
  final String bookId, title;

  /// Original resources, retaining the ZIP-relative CSS/font/image hierarchy.
  final String directory;
  final String sourceHash;
  final List<ReaderEpubSection> sections;
  final List<ReaderEpubNavigationNode> navigation;

  Future<String> readSection(String chapterId) async {
    final section = sections.where((s) => s.chapterId == chapterId).firstOrNull;
    if (section == null || !isReaderEpubResourcePath(section.path)) {
      throw const FormatException('EPUB章节没有对应的原书文档');
    }
    final bytes = await File(
      '$directory${Platform.pathSeparator}${section.path.replaceAll('/', Platform.pathSeparator)}',
    ).readAsBytes();
    if (readerEpubSourceHash(bytes) != section.sourceHash) {
      throw const FormatException('EPUB章节资源已变化，请重新打开本书');
    }
    return decodeReaderEpubText(bytes);
  }

  Map<String, dynamic> toJson() => {
    'bookId': bookId,
    'title': title,
    'directory': directory,
    'sourceHash': sourceHash,
    'sections': sections.map((section) => section.toJson()).toList(),
    'navigation': navigation.map((entry) => entry.toJson()).toList(),
  };
}

class ReaderEpubDocumentStore {
  ReaderEpubDocumentStore._();
  static final instance = ReaderEpubDocumentStore._();
  static const _version = 2;
  final _pending = <String, Future<ReaderEpubDocument>>{};

  Future<ReaderEpubDocument?> prepare(String bookId) =>
      ImportedBookStore.instance.epubDocument(bookId);

  Future<ReaderEpubDocument> prepareSource({
    required String bookId,
    required File source,
    required String title,
    required List<({String chapterId, String title, String text})> chapters,
    ParsedReaderEpubPublication? publication,
  }) {
    final pending = _pending.putIfAbsent(
      bookId,
      () => _prepare(bookId, source, title, chapters, publication),
    );
    return pending.whenComplete(() {
      if (identical(_pending[bookId], pending)) _pending.remove(bookId);
    });
  }

  Future<ReaderEpubDocument> _prepare(
    String bookId,
    File source,
    String title,
    List<({String chapterId, String title, String text})> chapters,
    ParsedReaderEpubPublication? publication,
  ) async {
    final bytes = await source.readAsBytes();
    final sourceHash = readerEpubSourceHash(bytes);
    final hashes = [
      for (final chapter in chapters) readerEpubCanonicalHash(chapter.text),
    ];
    final directory = Directory(
      '${source.parent.path}${Platform.pathSeparator}epub-document-v2',
    );
    final resources = Directory(
      '${directory.path}${Platform.pathSeparator}resources',
    );
    final marker = File(
      '${directory.path}${Platform.pathSeparator}publication.json',
    );
    if (publication == null && await marker.exists()) {
      try {
        final data = jsonDecode(await marker.readAsString()) as Map;
        if (data['version'] == _version && data['sourceHash'] == sourceHash) {
          final sections = [
            for (final raw in data['sections'] as List)
              ReaderEpubSection.fromJson(raw as Map),
          ];
          final paths = (data['resources'] as List).cast<String>();
          var complete = sections.length == chapters.length && paths.isNotEmpty;
          for (var i = 0; complete && i < sections.length; i++) {
            complete =
                sections[i].chapterId == chapters[i].chapterId &&
                sections[i].title == chapters[i].title &&
                sections[i].canonicalHash == hashes[i] &&
                isReaderEpubResourcePath(sections[i].path) &&
                paths.contains(sections[i].path);
          }
          for (final path in paths) {
            if (!complete) break;
            complete =
                isReaderEpubResourcePath(path) &&
                await File(
                  '${resources.path}${Platform.pathSeparator}${path.replaceAll('/', Platform.pathSeparator)}',
                ).exists();
          }
          if (complete && sections.isNotEmpty) {
            final storedNavigation = data['navigation'];
            List<ReaderEpubNavigationNode>? parsedNavigation;
            if (storedNavigation is List) {
              try {
                parsedNavigation = [
                  for (final entry in storedNavigation)
                    ReaderEpubNavigationNode.fromJson(entry as Map),
                ];
              } catch (_) {
                // Ignore a damaged navigation extension and rebuild it from
                // the original source below.
              }
            }
            // Older derived manifests predate publisher navigation. Parse it
            // from the source without changing chapters or their coordinates.
            final navigation =
                parsedNavigation ??
                publication?.navigation ??
                (await compute<Uint8List, ParsedReaderEpubPublication>(
                  _parseStoredPublication,
                  bytes,
                )).navigation;
            return ReaderEpubDocument(
              bookId: bookId,
              title: title,
              directory: resources.path,
              sourceHash: sourceHash,
              sections: List.unmodifiable(sections),
              navigation: _bindEpubNavigation(navigation, sections),
            );
          }
        }
      } catch (_) {
        // Rebuild incomplete derived resources from the retained source.
      }
    }
    final ParsedReaderEpubPublication parsed =
        publication ??
        await compute<Uint8List, ParsedReaderEpubPublication>(
          _parseStoredPublication,
          bytes,
        );
    if (parsed.sourceHash != sourceHash ||
        parsed.sections.length != chapters.length) {
      throw const FormatException('旧导入章节与原书目录无法一一对应，请重新导入以使用原书排版；原文本仍可阅读');
    }
    final current = List.generate(
      hashes.length,
      (i) => hashes[i] == parsed.sections[i].canonicalHash,
    ).every((same) => same);
    final legacy = List.generate(
      hashes.length,
      (i) => hashes[i] == parsed.sections[i].legacyCanonicalHash,
    ).every((same) => same);
    if (!current && !legacy) {
      throw const FormatException('旧章节缓存与原书内容无法保持原位置映射，原书排版不可用；原文本仍可阅读');
    }
    final sections = [
      for (var i = 0; i < chapters.length; i++)
        ReaderEpubSection(
          chapterId: chapters[i].chapterId,
          idref: parsed.sections[i].idref,
          spineIndex: parsed.sections[i].spineIndex,
          path: parsed.sections[i].path,
          title: chapters[i].title,
          mediaType: parsed.sections[i].mediaType,
          sourceHash: parsed.sections[i].sourceHash,
          canonicalHash: hashes[i],
          legacySource: !current,
        ),
    ];
    final temporary = Directory(
      '${source.parent.path}${Platform.pathSeparator}.epub-document-v2-${DateTime.now().microsecondsSinceEpoch}.tmp',
    );
    final backup = Directory('${temporary.path}.previous');
    await temporary.create();
    try {
      final root = '${temporary.path}${Platform.pathSeparator}resources';
      for (final entry in parsed.resources.entries) {
        if (!isReaderEpubResourcePath(entry.key)) {
          throw const FormatException('EPUB资源路径无效');
        }
        final file = File(
          '$root${Platform.pathSeparator}${entry.key.replaceAll('/', Platform.pathSeparator)}',
        );
        await file.parent.create(recursive: true);
        await file.writeAsBytes(entry.value, flush: true);
      }
      await File(
        '${temporary.path}${Platform.pathSeparator}publication.json',
      ).writeAsString(
        jsonEncode({
          'version': _version,
          'sourceHash': sourceHash,
          'resources': parsed.resources.keys.toList()..sort(),
          'sections': sections.map((section) => section.toJson()).toList(),
          'navigation': parsed.navigation
              .map((entry) => entry.toJson())
              .toList(),
        }),
        flush: true,
      );
      if (await directory.exists()) await directory.rename(backup.path);
      try {
        await temporary.rename(directory.path);
      } catch (_) {
        if (await backup.exists()) await backup.rename(directory.path);
        rethrow;
      }
      if (await backup.exists()) await backup.delete(recursive: true);
    } finally {
      if (await temporary.exists()) await temporary.delete(recursive: true);
    }
    return ReaderEpubDocument(
      bookId: bookId,
      title: title,
      directory: resources.path,
      sourceHash: sourceHash,
      sections: List.unmodifiable(sections),
      navigation: _bindEpubNavigation(parsed.navigation, sections),
    );
  }
}

ParsedReaderEpubPublication _parseStoredPublication(Uint8List bytes) =>
    parseImportedBookBytes(fileName: 'source.epub', bytes: bytes).epub!;

List<ReaderEpubNavigationNode> _bindEpubNavigation(
  List<ReaderEpubNavigationNode> navigation,
  List<ReaderEpubSection> sections,
) => List.unmodifiable([
  for (final entry in navigation) _bindEpubNavigationNode(entry, sections),
]);

ReaderEpubNavigationNode _bindEpubNavigationNode(
  ReaderEpubNavigationNode entry,
  List<ReaderEpubSection> sections,
) {
  final index = entry.sectionIndex;
  final section = index != null && index >= 0 && index < sections.length
      ? sections[index]
      : null;
  return ReaderEpubNavigationNode(
    label: entry.label,
    sectionIndex: section == null ? null : index,
    chapterId: section?.chapterId,
    fragment: section == null ? null : entry.fragment,
    children: List.unmodifiable([
      for (final child in entry.children)
        _bindEpubNavigationNode(child, sections),
    ]),
  );
}

String readerEpubSourceHash(List<int> bytes) =>
    sha256.convert(bytes).toString();

/// Cache bookkeeping can change without changing the source coordinate space.
String readerEpubCanonicalHash(String cacheText) {
  final content = ChapterContent.fromCacheText(cacheText);
  return readerEpubSourceHash(
    utf8.encode(
      ChapterContent(
        blocks: content.blocks,
        legacyText: content.legacyText,
      ).toCacheText(),
    ),
  );
}

bool isReaderEpubResourcePath(String path) =>
    path.isNotEmpty &&
    !path.startsWith('/') &&
    !path.contains('\\') &&
    !path.contains('\u0000') &&
    !path
        .split('/')
        .any((p) => p.isEmpty || p == '.' || p == '..' || p.contains(':'));

String resolveReaderEpubArchiveHref(String baseDirectory, String href) {
  Uri uri;
  try {
    uri = Uri.parse(href);
  } catch (_) {
    return '';
  }
  if (uri.hasScheme || uri.hasAuthority) return '';
  String path;
  try {
    path = Uri.decodeComponent(href.split('#').first.split('?').first);
  } catch (_) {
    return '';
  }
  if (path.isEmpty || path.contains('\\') || path.contains('\u0000')) return '';
  final parts = path.startsWith('/')
      ? <String>[]
      : baseDirectory.split('/').where((p) => p.isNotEmpty).toList();
  for (final part in path.split('/')) {
    if (part.isEmpty || part == '.') continue;
    if (part == '..') {
      if (parts.isEmpty) return '';
      parts.removeLast();
    } else {
      if (part.contains(':')) return '';
      parts.add(part);
    }
  }
  final resolved = parts.join('/');
  return isReaderEpubResourcePath(resolved) ? resolved : '';
}

String? readerEpubImageUrl(String sectionPath, String raw) {
  final uri = Uri.tryParse(raw);
  if (uri == null) return null;
  if (uri.hasScheme) {
    return uri.scheme == 'http' || uri.scheme == 'https' ? raw : null;
  }
  final slash = sectionPath.lastIndexOf('/');
  final path = resolveReaderEpubArchiveHref(
    slash < 0 ? '' : sectionPath.substring(0, slash),
    raw,
  );
  return path.isEmpty
      ? null
      : Uri(scheme: 'epub-resource', path: '/$path').toString();
}

String decodeReaderEpubText(List<int> bytes) {
  if (bytes.length >= 2 &&
      (bytes[0] == 0xff && bytes[1] == 0xfe ||
          bytes[0] == 0xfe && bytes[1] == 0xff)) {
    final littleEndian = bytes[0] == 0xff;
    final units = <int>[];
    for (var offset = 2; offset + 1 < bytes.length; offset += 2) {
      units.add(
        littleEndian
            ? bytes[offset] | bytes[offset + 1] << 8
            : bytes[offset] << 8 | bytes[offset + 1],
      );
    }
    if (bytes.length.isOdd) units.add(0xfffd);
    return String.fromCharCodes(units);
  }
  final start =
      bytes.length >= 3 &&
          bytes[0] == 0xef &&
          bytes[1] == 0xbb &&
          bytes[2] == 0xbf
      ? 3
      : 0;
  return utf8.decode(bytes.sublist(start), allowMalformed: true);
}
