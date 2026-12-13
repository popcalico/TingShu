import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/network/guard_interceptor.dart';
import 'family.dart';
import 'log_reporter.dart';

/// 名录里的一条推荐。
///
/// 为什么是"书名 + 演员 + 关键词"而不是直接存 B 站视频 id：
/// B 站上的评书经常被删、被换 UP 主重传，写死 id 过几个月就会失效。
/// 存关键词，每次按名字重新搜，能一直找到"现在还在的那一版"。
class RecommendItem {
  const RecommendItem({
    required this.title,
    this.author = '',
    this.keyword = '',
    this.note = '',
  });

  final String title;
  final String author;

  /// 搜索词（不填就按"评书 演员 书名"拼）
  final String keyword;

  /// 给家属看的一句话（"经典 365 回"），界面上不一定显示
  final String note;

  String get searchText =>
      keyword.trim().isNotEmpty ? keyword.trim() : '评书 ${author.trim()} $title'.trim();

  Map<String, dynamic> toJson() => {
        'title': title,
        'author': author,
        'keyword': keyword,
        'note': note,
      };

  static RecommendItem? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final title = '${raw['title'] ?? ''}'.trim();
    if (title.isEmpty) return null;
    return RecommendItem(
      title: title,
      author: '${raw['author'] ?? ''}'.trim(),
      keyword: '${raw['keyword'] ?? ''}'.trim(),
      note: '${raw['note'] ?? ''}'.trim(),
    );
  }
}

/// 标准推荐名录。
///
/// 起因：靠"B 站播放量最高"来挑，质量不可控——同一批词搜出来，
/// 有时是《白眉大侠》，有时是某个 UP 主自己剪的"XX 故事会"。
/// 家属没法每次都替老人把关。
///
/// 所以改成"清单制"：服务器上放一份人工挑过的书单，
/// App 点"推荐一本"时按清单顺序往下找，找到能放的就播。
/// 清单随时可以在服务器上改（`/tingshu/recommend.json`），不用发版。
class RecommendCatalog {
  RecommendCatalog._();
  static final RecommendCatalog instance = RecommendCatalog._();

  /// 和服务器的更新包放同一个目录，改完立刻生效
  static const String url = 'https://ali.popcalico.top/tingshu/recommend.json';

  static const _kItems = 'ts_rec_catalog';
  static const _kAt = 'ts_rec_catalog_at';
  static const _kDirty = 'ts_rec_catalog_dirty';
  static const _kCustom = 'ts_rec_catalog_custom';

  /// 多久去服务器看一眼。名录是人工维护的，一天两次足够。
  static const staleAfter = Duration(hours: 12);

  final Dio _dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 8),
    receiveTimeout: const Duration(seconds: 12),
  ))..interceptors.add(const NetGuardInterceptor(name: 'catalog'));

  List<RecommendItem> _items = const [];
  DateTime? _updatedAt;
  bool _loaded = false;
  String? _lastError;

  /// 手机上改过、还没同步到服务器
  bool _dirty = false;
  bool get dirty => _dirty;

  /// 这份名录是"自己家的"（改过或拉到了家庭私有的那份）：
  /// 为 true 时不再从服务器默认名录同步（1.2.2 起名录按家庭私有）
  bool _custom = false;
  bool get custom => _custom;

  List<RecommendItem> get items => List.unmodifiable(_items);
  DateTime? get updatedAt => _updatedAt;
  String? get lastError => _lastError;
  int get count => _items.length;

  /// 本地有没有可用的名录（离线时靠它）
  bool get hasLocal => _items.isNotEmpty;

  bool get _stale {
    final at = _updatedAt;
    if (at == null) return true;
    return DateTime.now().difference(at) > staleAfter;
  }

  /// 测试用：把单例状态清干净（生产代码不调）
  @visibleForTesting
  void resetForTest() {
    _items = const [];
    _updatedAt = null;
    _loaded = false;
    _dirty = false;
    _lastError = null;
  }

  /// 先把本地存的那份读出来（不发网络请求，启动时用）
  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final sp = await SharedPreferences.getInstance();
      final raw = sp.getString(_kItems);
      if (raw != null && raw.isNotEmpty) {
        _items = parse(raw);
      }
      final ms = sp.getInt(_kAt) ?? 0;
      if (ms > 0) _updatedAt = DateTime.fromMillisecondsSinceEpoch(ms);
      _dirty = sp.getBool(_kDirty) ?? false;
      _custom = sp.getBool(_kCustom) ?? false;
      debugPrint('[catalog] 本地名录 ${_items.length} 条${_dirty ? "（有未同步修改）" : ""}');
    } catch (e) {
      debugPrint('[catalog] 读本地名录失败：$e');
    }
  }

  /// 点"推荐一本"时调：过期就顺手更新一次。
  ///
  /// 失败不影响推荐——继续用本地那份旧的，总比没有好。
  Future<void> ensureFresh() async {
    await load();
    if (_custom) return;      // 自己家的名录，不再跟服务器同步
    if (!_stale) return;
    await refresh();
  }

  /// 强制去服务器拉一份（家属在设置里点"更新名录"也是走这里）
  Future<bool> refresh() async {
    // 有家庭时先问服务器"我们家有没有自己的一份"
    Map<String, dynamic>? famDoc;
    try {
      final res = await _dio.get<dynamic>(
        '${LogReporter.base}/catalog',
        options: Options(headers: Family.instance.headers()),
      );
      final body = res.data;
      if (body is Map && body['scope'] == 'family') {
        famDoc = body.cast<String, dynamic>();
      }
    } catch (_) {}
    if (famDoc != null) {
      final items = parse(jsonEncode(famDoc['items']));
      if (items.isNotEmpty) {
        _items = items;
        _updatedAt = DateTime.now();
        _custom = true;          // 家里那份就是"自己家的"
        _dirty = false;
        _lastError = null;
        await _save();
        debugPrint('[catalog] 用家庭名录，${items.length} 条');
        return true;
      }
    }

    try {
      final res = await _dio.get<dynamic>(
        url,
        // 名录是要"最新"的，别让 CDN/中间层缓存太久
        options: Options(headers: {'Cache-Control': 'no-cache'}),
      );
      final raw = res.data is String ? res.data as String : jsonEncode(res.data);
      final items = parse(raw);
      if (items.isEmpty) {
        _lastError = '服务器上的名录是空的';
        return false;
      }
      _items = items;
      _updatedAt = DateTime.now();
      _lastError = null;
      // 服务器这份就是最新的，本地的"未同步"标记作废
      _dirty = false;
      await _save();
      debugPrint('[catalog] 更新成功，${items.length} 条');
      return true;
    } catch (e) {
      _lastError = '$e';
      debugPrint('[catalog] 更新失败：$e');
      return false;
    }
  }

  // ---------------- 手机上编辑 ----------------

  /// 整份替换（导入/恢复用）
  Future<void> replaceAll(List<RecommendItem> items) async {
    _items = List.unmodifiable(items);
    _dirty = true;
    _custom = true;
    await _save();
  }

  Future<void> add(RecommendItem item) async {
    _items = List.unmodifiable([..._items, item]);
    _dirty = true;
    _custom = true;
    await _save();
  }

  Future<void> updateAt(int index, RecommendItem item) async {
    if (index < 0 || index >= _items.length) return;
    final next = [..._items];
    next[index] = item;
    _items = List.unmodifiable(next);
    _dirty = true;
    _custom = true;
    await _save();
  }

  Future<void> removeAt(int index) async {
    if (index < 0 || index >= _items.length) return;
    final next = [..._items]..removeAt(index);
    _items = List.unmodifiable(next);
    _dirty = true;
    _custom = true;
    await _save();
  }

  /// 上移/下移：名录是"按顺序推荐"，顺序就是优先级
  Future<void> move(int from, int to) async {
    if (from < 0 || from >= _items.length) return;
    if (to < 0 || to >= _items.length) return;
    if (from == to) return;
    final next = [..._items];
    final it = next.removeAt(from);
    next.insert(to, it);
    _items = List.unmodifiable(next);
    _dirty = true;
    _custom = true;
    await _save();
  }

  /// 把手机上的名录同步到服务器。
  ///
  /// 服务器会同时刷新静态文件（`/tingshu/recommend.json`），
  /// 所以其它手机下次拉取拿到的就是这份。
  Future<bool> push() async {
    // 没令牌（自己 clone 编译的版本）就别发：只会换来 401
    if (!LogReporter.hasToken) {
      _lastError = '这个安装包没有配置日志令牌，同步不了名录';
      return false;
    }
    try {
      final res = await _dio.put<dynamic>(
        '${LogReporter.base}/catalog',
        data: jsonEncode({'items': _items.map((e) => e.toJson()).toList()}),
        options: Options(headers: Family.instance.headers()),
      );
      final data = res.data;
      final ok = res.statusCode == 200 &&
          data is Map &&
          data['ok'] == true;
      if (!ok) {
        _lastError = '服务器拒绝了（HTTP ${res.statusCode}）';
        return false;
      }
      _dirty = false;
      _custom = true;          // 推上去之后就是"自己家的"，不再被默认名录覆盖
      _updatedAt = DateTime.now();
      _lastError = null;
      await _save();
      debugPrint('[catalog] 已同步到服务器，${_items.length} 条');
      return true;
    } catch (e) {
      _lastError = '$e';
      debugPrint('[catalog] 同步失败：$e');
      return false;
    }
  }

  Future<void> _save() async {
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(
        _kItems,
        jsonEncode({
          'version': 1,
          'items': _items.map((e) => e.toJson()).toList(),
        }),
      );
      await sp.setInt(_kAt, _updatedAt?.millisecondsSinceEpoch ?? 0);
      await sp.setBool(_kDirty, _dirty);
      await sp.setBool(_kCustom, _custom);
    } catch (_) {}
  }

  /// 解析服务器返回的名录。抽成纯函数，方便单测。
  ///
  /// 两种形状都认：`{"items": [...]}`（现在用的）和直接一个数组（手工改的时候容易写成这样）。
  static List<RecommendItem> parse(String raw) {
    try {
      final data = jsonDecode(raw);
      final list = data is List ? data : (data is Map ? data['items'] : null);
      if (list is! List) return const [];
      final out = <RecommendItem>[];
      final seen = <String>{};
      for (final e in list) {
        final item = RecommendItem.fromJson(e);
        if (item == null) continue;
        // 同名重复条目只留第一条，免得推荐时同一个名字试两遍
        if (!seen.add('${item.author}|${item.title}')) continue;
        out.add(item);
      }
      return out;
    } catch (_) {
      return const [];
    }
  }
}
