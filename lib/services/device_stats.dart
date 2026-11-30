import '../models/ting.dart';
import 'app_log.dart';
import 'cache/cache_engine.dart';
import 'library.dart';
import 'network_guard.dart';

/// 设备"体检"信息：家属在日志页点开一条，或者看"远程"页时，
/// 一眼能看到这台手机装的是哪版、占了多少存储、缓存了哪些书。
///
/// 为什么要在这里汇总而不是各页面自己拼：这些数字来自四个地方
/// （AppLog / CacheEngine / Library / NetworkGuard），
/// 拼错了就会出现"日志里说 1.1.30、更新页说 1.1.35"这种互相矛盾的话。
class DeviceStats {
  const DeviceStats._();

  /// 一次汇总。任何一项取不到都退回 0/空，不抛异常——
  /// 这是"看情况用的附加信息"，不该因为它挂了就打不开日志。
  static Future<Map<String, dynamic>> collect({int maxBooks = 30}) async {
    final log = AppLog.instance;
    final cache = CacheEngine.instance;
    final lib = Library.instance;

    final books = <Map<String, dynamic>>[];
    try {
      final grouped = cache.byBook();
      for (final b in grouped.take(maxBooks)) {
        final src = b['source'] as TingSource? ?? TingSource.bili;
        final item = lib.find(src, '${b['bookId'] ?? ''}');
        final total = item?.book.chapters.length ?? 0;
        books.add({
          'title': b['title'],
          'source': (b['source'] as TingSource?)?.id ?? '',
          'cached': b['cached'],
          'total': total,
          'bytes': b['bytes'],
        });
      }
    } catch (_) {}

    // 书架清单：家属在外面要"推一本指定的书"，得先知道老人手机上有哪些
    final shelf = <Map<String, dynamic>>[];
    try {
      for (final it in lib.shelf.take(60)) {
        shelf.add({
          'id': it.book.id,
          'source': it.book.source.id,
          'title': it.book.title,
          'author': it.book.author,
          'count': it.book.chapters.length,
        });
      }
    } catch (_) {}

    return {
      'versionName': log.versionName,
      'versionCode': log.versionCode,
      'model': log.model,
      'manufacturer': log.manufacturer,
      'sdk': log.sdk,
      'deviceName': log.deviceName,
      'deviceId': log.deviceId,
      'cacheBytes': cache.usedBytes,
      'cacheLimit': cache.limitBytes,
      'cacheCount': cache.cachedTotal,
      'cacheBooks': books,
      'shelf': shelf,
      'shelfCount': lib.shelf.length,
      'wifiOnly': lib.wifiOnly,
      'net': NetworkGuard.instance.kind.code,
      'netMetered': NetworkGuard.instance.metered,
      'at': DateTime.now().millisecondsSinceEpoch,
    };
  }

  /// 把服务器上的 stats（可能是老版本没带的，也可能是 map<dynamic,dynamic>）读成安全值
  static int intOf(Map? m, String key) {
    final v = m == null ? null : m[key];
    if (v is num) return v.toInt();
    return int.tryParse('${v ?? ''}') ?? 0;
  }

  static List<Map<String, dynamic>> shelfOf(Map? m) {
    final raw = m == null ? null : m['shelf'];
    if (raw is! List) return const [];
    return raw.whereType<Map>().map((e) => e.cast<String, dynamic>()).toList();
  }

  static List<Map<String, dynamic>> booksOf(Map? m) {
    final raw = m == null ? null : m['cacheBooks'];
    if (raw is! List) return const [];
    return raw.whereType<Map>().map((e) => e.cast<String, dynamic>()).toList();
  }
}
