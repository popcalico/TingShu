import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/network/guard_interceptor.dart';
import 'app_log.dart';
import 'device_stats.dart';
import 'network_guard.dart';

/// 服务器上的一台设备
class RemoteDevice {
  RemoteDevice({
    required this.deviceId,
    this.name = '',
    required this.deviceName,
    required this.model,
    required this.versionName,
    required this.lastAt,
    required this.count,
    this.versionCode = 0,
    this.stats,
  });

  final String deviceId;

  /// 服务端算好的**唯一**显示名（家庭别名 > 设备自报 > 机型）。
  /// 客户端不要自己拼 deviceName/model 了，那正是"同一台机器三个名字"的来源。
  final String name;
  final String deviceName;
  final String model;
  final String versionName;
  final int versionCode;
  final DateTime? lastAt;
  final int count;

  /// 该设备最近一次上报带来的体检信息（版本/存储/缓存清单）
  final Map<String, dynamic>? stats;

  /// 显示用：服务端 name → 自报 deviceName → 机型 → 未命名
  String get label {
    if (name.isNotEmpty) return name;
    if (deviceName.isNotEmpty) return deviceName;
    if (model.isNotEmpty) return model;
    return '未命名设备';
  }

  static RemoteDevice fromJson(Map<String, dynamic> m) => RemoteDevice(
        deviceId: '${m['deviceId'] ?? ''}',
        name: '${m['name'] ?? ''}',
        deviceName: '${m['deviceName'] ?? ''}',
        model: '${m['model'] ?? ''}',
        versionName: '${m['versionName'] ?? ''}',
        versionCode: (m['versionCode'] as num?)?.toInt() ?? 0,
        lastAt: (m['lastAt'] as num?) == null
            ? null
            : DateTime.fromMillisecondsSinceEpoch((m['lastAt'] as num).toInt()),
        count: (m['count'] as num?)?.toInt() ?? 0,
        stats: m['stats'] is Map ? (m['stats'] as Map).cast<String, dynamic>() : null,
      );
}

/// 日志上报 / 回读。
///
/// - **上报**：启动后把本地没发过的打包推上去，失败就等下次启动，不重试不打扰。
/// - **回读**：家属或 AI 想分析时，把服务器上某台设备的日志拉回来。
///
/// 地址写在这里，**令牌不写**。
///
/// 早先 token 是 `static const` 硬编码在源码里的，而仓库是公开的——
/// 等于把"读所有设备日志 + 给任意手机下发远程指令"的钥匙挂在网上
/// （2026-12-01 排查陌生设备 PGZ110 时确认，见 docs/09-设备日志.md）。
///
/// 现在改成构建时注入：
///     flutter build apk --release --dart-define=TS_LOG_TOKEN=xxx
/// 源码、git 历史、公开仓库里都查不到它。
/// 没注入时 [token] 是空串，上报和远程会**自动关掉**——
/// 别人 clone 下来直接编译也能正常听书，只是没有日志回传。
class LogReporter {
  LogReporter._();
  static final LogReporter instance = LogReporter._();

  static const String base = 'https://ali.popcalico.top/tingshu-log';

  /// 构建时注入；源码里没有值
  static const String token = String.fromEnvironment('TS_LOG_TOKEN');

  /// 有没有配令牌。没配就不发请求，免得撞 401 刷屏
  static bool get hasToken => token.isNotEmpty;

  /// 额外的请求头（家庭/设备/版本），由 main 启动时注入。
  /// 这里不 import Family：Family 要用 LogReporter，直接互相 import 会成环。
  static Map<String, String> Function()? extraHeaders;

  static const _kLastSent = 'ts_log_sent_at';

  final Dio _dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 12),
    receiveTimeout: const Duration(seconds: 25),
    headers: {'X-TS-Token': token},
    validateStatus: (s) => s != null && s < 500,
  ))
    ..interceptors.add(const NetGuardInterceptor(name: 'log'))
    ..interceptors.add(InterceptorsWrapper(onRequest: (opt, handler) {
      final extra = extraHeaders?.call();
      if (extra != null) opt.headers.addAll(extra);
      handler.next(opt);
    }));

  int? _cursor;
  String? _lastError;
  DateTime? _lastOkAt;
  int _lastCount = 0;

  /// 自动上报：App 活着就每 3 分钟看一眼有没有新日志。
  ///
  /// 老人不会主动点"上传"，手机也可能随时被系统杀掉。原来只在启动时发一次，
  /// 结果"白天听了一整天，晚上被杀掉"这一整天的记录就一条都没上去。
  /// 现在：播放时 Flutter 引擎是活的（前台服务），定时器照样跑，日志边产生边回传。
  Timer? _autoTimer;
  Timer? _soonTimer;
  bool _busy = false;
  DateTime? _lastAttemptAt;

  String? get lastError => _lastError;
  DateTime? get lastOkAt => _lastOkAt;
  DateTime? get lastAttemptAt => _lastAttemptAt;
  int get lastCount => _lastCount;

  /// 启动时调一次（幂等）
  void startAuto() {
    if (_autoTimer != null) return;
    _autoTimer = Timer.periodic(const Duration(minutes: 3), (_) {
      unawaited(_tick());
    });
  }

  Future<void> _tick() async {
    if (_busy) return;
    try {
      await AppLog.instance.init();
      final cursor = await _readCursor();
      // 没有新日志就什么都不做——不读盘、不发请求，省电
      if (AppLog.instance.lastEventMs <= cursor) return;
      await reportNow();
    } catch (_) {}
  }

  /// 尽快发一次（延时一点点，等这一批日志落盘）。
  ///
  /// 连续触发时只保留最后一次：启动、回前台、开始播放、报错可能挨着发生，
  /// 没必要同时发四遍。
  void reportSoon({Duration delay = const Duration(seconds: 3)}) {
    _soonTimer?.cancel();
    _soonTimer = Timer(delay, () {
      unawaited(reportNow());
    });
  }

  /// 把本地未上报的日志推到服务器。
  ///
  /// 返回 true 表示服务器收下了（游标已前移）。
  /// 任何失败都吞掉——日志上报不该影响用户。
  Future<bool> reportNow({int maxEntries = 800}) async {
    // 没注入令牌（别人 clone 自行编译）就不发，别去撞 401
    if (!hasToken) {
      _lastError = '没有配置日志令牌（TS_LOG_TOKEN），已关闭上报';
      return false;
    }
    // 日志体积很小，但"只用 WiFi"是个承诺：移动数据下就一律不发，
    // 等连上 WiFi 由定时器一次性补传（游标保证不丢）。
    if (NetworkGuard.instance.blocked) {
      _lastError = '移动数据下已暂停上报（连上 WiFi 自动补传）';
      return false;
    }
    if (_busy) return false;
    _busy = true;
    _lastAttemptAt = DateTime.now();
    try {
      await AppLog.instance.init();
      if (!AppLog.instance.ready) return false;

      final since = await _readCursor();
      // 读 7 天：本地留 14 天，但正常不会积这么久；
      // 真积压了也分批发，不会一个请求几 MB 传上去。
      final all = await AppLog.instance.readDays(7);
      final pending = all
          .where((e) => e.at.millisecondsSinceEpoch > since)
          .toList()
        ..sort((a, b) => a.at.compareTo(b.at));
      if (pending.isEmpty) {
        _lastOkAt = DateTime.now();
        _lastCount = 0;
        return true;
      }

      // **从最老的开始发**。
      // 原来取的是最后 800 条，游标一跳，中间那段就永远发不出去了——
      // 积压一次就等于丢掉几天的记录。
      final batch = pending.take(maxEntries).toList();

      final res = await _dio.post<dynamic>(
        '$base/report',
        data: jsonEncode({
          ...AppLog.instance.deviceInfo(),
          // 老设备号交给服务器合并，避免同一台手机在列表里出现两次
          'legacyIds': AppLog.instance.legacyIds,
          'sentAt': DateTime.now().millisecondsSinceEpoch,
          // 设备体检信息：家属在日志页点开任意一条就能看到版本、存储、缓存清单，
          // 不用再让老人自己去找。取不到就传空，服务器会保留上一次的。
          'stats': await _collectStats(),
          'entries': batch.map((e) => e.toJson()).toList(),
        }),
      );
      final body = _asMap(res.data);
      if (res.statusCode == 200 && body != null && body['ok'] == true) {
        await _writeCursor(batch.last.at.millisecondsSinceEpoch);
        _lastOkAt = DateTime.now();
        _lastError = null;
        _lastCount = batch.length;
        // 还有积压就接着发下一批（别等 3 分钟后的定时器）
        if (pending.length > batch.length) reportSoon(delay: const Duration(seconds: 2));
        return true;
      }
      _lastError = _explain(res.statusCode, body);
      return false;
    } catch (e) {
      _lastError = '$e';
      return false;
    } finally {
      _busy = false;
    }
  }

  Future<Map<String, dynamic>?> _collectStats() async {
    try {
      return await DeviceStats.collect();
    } catch (e) {
      // 体检信息只是附加内容，坏了不能影响日志上报
      return null;
    }
  }

  Future<int> _readCursor() async {
    if (_cursor != null) return _cursor!;
    try {
      final sp = await SharedPreferences.getInstance();
      _cursor = sp.getInt(_kLastSent) ?? 0;
    } catch (_) {
      _cursor = 0;
    }
    return _cursor!;
  }

  Future<void> _writeCursor(int ms) async {
    _cursor = ms;
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setInt(_kLastSent, ms);
    } catch (_) {}
  }

  /// 改服务器上的设备显示名（手机上改名字也走这里，两边一致）
  Future<bool> renameDevice(String deviceId, String name) async {
    if (!hasToken) return false;   // 没有令牌就不去试
    try {
      final res = await _dio.post<dynamic>(
        '$base/rename',
        data: jsonEncode({'device': deviceId, 'name': name}),
      );
      final body = _asMap(res.data);
      return res.statusCode == 200 && body != null && body['ok'] == true;
    } catch (_) {
      return false;
    }
  }

  /// 删掉一台设备的全部日志（清掉重装/测试留下的多余设备）
  Future<bool> deleteDevice(String deviceId) async {
    if (!hasToken) return false;   // 没有令牌就不去试
    try {
      final res = await _dio.delete<dynamic>(
        '$base/device',
        queryParameters: {'device': deviceId},
      );
      final body = _asMap(res.data);
      return res.statusCode == 200 && body != null && body['ok'] == true;
    } catch (_) {
      return false;
    }
  }

  /// 服务器上都有哪些设备回传过
  Future<List<RemoteDevice>> listDevices() async {
    if (!hasToken) throw Exception('这台手机的安装包没有配置日志令牌，看不了服务器上的日志');
    final res = await _dio.get<dynamic>('$base/list');
    final body = _asMap(res.data);
    if (body == null || body['ok'] != true) {
      throw Exception(_explain(res.statusCode, body));
    }
    final list = (body['devices'] as List?) ?? const [];
    return list
        .whereType<Map>()
        .map((e) => RemoteDevice.fromJson(e.cast<String, dynamic>()))
        .toList();
  }

  /// 拉某台设备最近的日志（新的在前）
  Future<List<LogEntry>> fetchTail(String deviceId, {int limit = 300}) async {
    if (!hasToken) throw Exception('这台手机的安装包没有配置日志令牌，看不了服务器上的日志');
    final res = await _dio.get<dynamic>(
      '$base/tail',
      queryParameters: {'device': deviceId, 'limit': limit},
    );
    final body = _asMap(res.data);
    if (body == null || body['ok'] != true) {
      throw Exception(_explain(res.statusCode, body));
    }
    final list = (body['entries'] as List?) ?? const [];
    final out = list
        .whereType<Map>()
        .map((e) => LogEntry.fromJson(e.cast<String, dynamic>()))
        .toList();
    out.sort((a, b) => b.at.compareTo(a.at));
    return out;
  }

  /// 整台设备的全量日志（纯文本，直接交给 AI 分析）
  Future<String> fetchExport(String deviceId) async {
    if (!hasToken) throw Exception('这台手机的安装包没有配置日志令牌，导不出日志');
    final res = await _dio.get<dynamic>(
      '$base/export',
      queryParameters: {'device': deviceId},
      options: Options(responseType: ResponseType.plain),
    );
    if (res.statusCode != 200) throw Exception('HTTP ${res.statusCode}');
    return '${res.data}';
  }

  static Map<String, dynamic>? _asMap(Object? data) {
    if (data is Map) return data.cast<String, dynamic>();
    if (data is String) {
      try {
        final m = jsonDecode(data);
        if (m is Map) return m.cast<String, dynamic>();
      } catch (_) {}
    }
    return null;
  }

  String _explain(int? code, Map<String, dynamic>? body) {
    if (code == 401 || code == 403) return '鉴权失败（token 不对）';
    if (code == 404) return '服务器上没有这个接口（nginx 没配 /tingshu-log/）';
    if (body != null && body['error'] != null) return '${body['error']}';
    return 'HTTP $code';
  }
}
