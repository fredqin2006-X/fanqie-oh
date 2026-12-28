import '../models/media_item.dart';
import '../models/shuqi_book.dart';
import '../services/backend_transport.dart';

/// 书旗搜索的加载函数。
typedef ShuqiSearchLoader = Future<Map<String, dynamic>> Function(String key);
typedef CancellableShuqiSearchLoader =
    Future<Map<String, dynamic>> Function(String key, BackendRequest request);

/// 书旗搜索：单次返回全量结果，按 `kind:id` 去重。
///
/// 后端已经把条目归一化成 `shuqiMediaItemFromSearch` 认识的形状；这里只做
/// 去重，避免同一本书在多个推荐模块里重复出现。
Future<List<MediaItem>> loadShuqiSearch(
  ShuqiSearchLoader loader,
  String query,
) async {
  final payload = await loader(query);
  return parseShuqiSearchPayload(payload);
}

/// Shuqi variant used by aggregate search to bind only this endpoint's
/// backend work to its stop/input-change request handle.
Future<List<MediaItem>> loadCancellableShuqiSearch(
  CancellableShuqiSearchLoader loader,
  String query,
  BackendRequest request,
) async {
  final payload = await loader(query, request);
  return parseShuqiSearchPayload(payload);
}

List<MediaItem> parseShuqiSearchPayload(Map<String, dynamic> payload) {
  final data = payload['data'];
  final items = <MediaItem>[];
  final seen = <String>{};
  if (data is List) {
    for (final entry in data) {
      if (entry is! Map) continue;
      final item = shuqiMediaItemFromSearch(Map<String, dynamic>.from(entry));
      if (item.id.isEmpty) continue;
      if (seen.add('${item.kind}:${item.id}')) items.add(item);
    }
  }
  return items;
}
