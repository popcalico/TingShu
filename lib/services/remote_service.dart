import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/network/guard_interceptor.dart';
import '../models/ting.dart';
import '../player/ting_player.dart';
import 'app_log.dart';
import 'library.dart';
import 'log_reporter.dart';
import 'network_guard.dart';

/// 远程"拉回来"：老人误触之后，家属在外面把播放恢复到原来的位置。
///
/// 为什么需要它：老人点错一下，可能跳到别的书、跳到第 80 回、或者把进度拖没了。
/// 电话里教他点回去是不现实的（他连自己点了什么都不知道），
/// 所以走"服务器下发指令 + 手机自己轮询执行"这条路。
///
/// 设计要点：
/// - **轮询 10 秒**：家属按下"恢复"，老人手机上最多十秒就生效。
///   请求很小（一个 JSON），比常驻长连接省电、也不会被 ROM 杀后台断掉。
/// - **只认比上次更新的指令 id**：避免同一条指令被反复执行（尤其切回前台时）。
/// - **书必须已经在书架里**：不在书架就回报失败原因，绝不偷偷去网上搜——
///   那会让老人手机在流量下自己跑起来。
/// - "只用 WiFi" 开着且当前是移动数据时**不轮询**，守住流量的承诺。
class RemoteService extends ChangeNotifier {
  RemoteService._();
  static final RemoteService instance = RemoteService._();

  static const _kAppliedId = 'ts_remote_applied_id';

  /// 轮询间隔。家属那边看到的"约 10 秒内生效"就是这个值。
  static const pollEvery = Duration(seconds: 10);

  /// 状态心跳间隔：家属挑"恢复到哪儿"时靠它看到时间线
  static const _pushEvery = Duration(seconds: 30);

  final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 8),
      receiveTimeout: const Duration(seconds: 12),
      headers: {'X-TS-Token': LogReporter.token},
      responseType: ResponseType.json,
    ),
  )..interceptors.add(const NetGuardInterceptor(name: 'remote'));

  Timer? _poll;
  Timer? _pushTimer;
  bool _started = false;
  bool _busy = false;

  int _appliedId = 0;
  int get appliedId => _appliedId;

  DateTime? _lastCheckAt;
  String? _lastError;
  String? _lastResult;

  DateTime? get lastCheckAt => _lastCheckAt;
  String? get lastError => _lastError;
  String? get lastResult => _lastResult;

  static String get base => LogReporter.base;

  Future<void> start() async {
    if (_started) return;
    // 安装包没注入日志令牌（自己 clone 编译的），远程功能整体关闭
    if (!LogReporter.hasToken) return;
    _started = true;
    try {
      final sp = await SharedPreferences.getInstance();
      _appliedId = sp.getInt(_kAppliedId) ?? 0;
    } catch (_) {}

    TingPlayer.instance.addListener(_onPlayerChanged);
    _poll = Timer.periodic(pollEvery, (_) => check());
    _pushTimer = Timer.periodic(_pushEvery, (_) => pushState());
    unawaited(check());
    // 启动时先报一次当前位置，家属那边立刻就能看到
    unawaited(pushState());
  }

  void stop() {
    _poll?.cancel();
    _pushTimer?.cancel();
    _poll = null;
    _pushTimer = null;
    _started = false;
  }

  /// 去服务器看有没有新指令。失败静默（下一轮再试）。
  Future<void> check() async {
    if (!LogReporter.hasToken) return;
    if (_busy) return;
    if (NetworkGuard.instance.blocked) return;
    final id = AppLog.instance.deviceId;
    if (id.isEmpty) return;
    _busy = true;
    try {
      final res = await _dio.get<dynamic>(
        '$base/remote',
        queryParameters: {'device': id},
      );
      final body = _asMap(res.data);
      _lastCheckAt = DateTime.now();
      _lastError = null;
      final cmd = body?['command'];
      if (cmd is Map) {
        final cid = _intOf(cmd['id']);
        if (cid > _appliedId) await _apply(cmd.cast<String, dynamic>());
      }
    } catch (e) {
      _lastError = '$e';
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  Future<void> _apply(Map<String, dynamic> cmd) async {
    final id = _intOf(cmd['id']);
    final action = '${cmd['action'] ?? ''}';
    var ok = false;
    var msg = '';

    try {
      if (action == 'pause') {
        await TingPlayer.instance.pause();
        ok = true;
        msg = '已暂停播放';
      } else {
        final book = cmd['book'] is Map ? (cmd['book'] as Map) : const {};
        final src = TingSourceLabel.parse('${book['source'] ?? ''}');
        var item = Library.instance.find(src, '${book['id'] ?? ''}');
        if (item == null && book['chapters'] is List) {
          // 家属"推一本指定的书"会带整份回目：对方书架上没有也能直接加进来。
          // 这是唯一允许在对方手机上新增书的路径——它不是"偷偷联网搜书"，
          // 书名、回目都是家属明确选好的。
          try {
            final pushed = TingBook.fromJson({
              'id': '${book['id'] ?? ''}',
              'source': '${book['source'] ?? ''}',
              'title': '${book['title'] ?? ''}',
              'author': '${book['author'] ?? ''}',
              'chapters': book['chapters'],
            });
            if (pushed.chapters.isNotEmpty) {
              item = await Library.instance.put(pushed);
            }
          } catch (_) {}
        }
        if (item == null) {
          // 没有任何回目信息就不动老人的手机：宁可报失败，也不让它联网搜书
          msg = '书不在书架里，且没有回目信息（${book['title'] ?? '未知'}）';
        } else {
          final chapters = item.book.chapters;
          if (chapters.isEmpty) {
            msg = '这本书还没有回目，先让手机加载一下';
          } else {
            final idx = _intOf(cmd['chapterIndex']).clamp(0, chapters.length - 1);
            final pos = _intOf(cmd['positionMs']);
            await TingPlayer.instance.open(item.book, idx, positionMs: pos, from: 'remote');
            ok = true;
            msg = '已回到《${item.book.title}》第 ${idx + 1} 回';
          }
        }
      }
    } catch (e) {
      msg = '$e';
    }

    // 先记下 id，再回执：宁可重复漏执行一次，也不能每 10 秒重放同一刀
    await _remember(id);
    _lastResult = msg;
    AppLog.instance.event('remote.apply', '远程指令：$msg', data: {
      'id': id,
      'action': action,
      'ok': ok,
    });
    unawaited(_ack(id, ok, msg));
    notifyListeners();
  }

  Future<void> _remember(int id) async {
    _appliedId = id;
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setInt(_kAppliedId, id);
    } catch (_) {}
  }

  Future<void> _ack(int id, bool ok, String message) async {
    try {
      await _dio.post<dynamic>(
        '$base/remote/ack',
        data: jsonEncode({
          'deviceId': AppLog.instance.deviceId,
          'id': id,
          'ok': ok,
          'message': message,
        }),
      );
    } catch (_) {}
  }

  /// 把当前位置报给服务器，家属那边才有"误触之前"这个选项。
  Future<void> pushState() async {
    if (!LogReporter.hasToken) return;
    final p = TingPlayer.instance;
    final b = p.book;
    if (b == null) return;
    if (NetworkGuard.instance.blocked) return;
    try {
      await _dio.post<dynamic>(
        '$base/state',
        data: jsonEncode({
          'deviceId': AppLog.instance.deviceId,
          'state': {
            'bookId': b.id,
            'source': b.source.id,
            'title': b.title,
            'chapterIndex': p.index,
            'chapterTitle': p.chapter?.numbered ?? '',
            'positionMs': p.position.inMilliseconds,
            'total': b.chapters.length,
            'playing': p.isPlaying,
          },
        }),
      );
    } catch (_) {}
  }

  void _onPlayerChanged() {
    // 播放器每秒都会 notify（进度），这里只在**换回**时补一次。
    // 不能把 playing 也算进 key：一开播会推两条（准备中一条、出声一条），
    // 家属看到的"最近听过"每一回都重复。
    final p = TingPlayer.instance;
    final key = '${p.book?.id ?? ''}|${p.index}';
    if (key == _lastPushKey) return;
    _lastPushKey = key;
    unawaited(pushState());
  }

  String _lastPushKey = '';

  static Map<String, dynamic>? _asMap(Object? v) {
    if (v is Map) return v.cast<String, dynamic>();
    if (v is String && v.isNotEmpty) {
      try {
        final d = jsonDecode(v);
        if (d is Map) return d.cast<String, dynamic>();
      } catch (_) {}
    }
    return null;
  }

  static int _intOf(Object? v) {
    if (v is num) return v.toInt();
    return int.tryParse('${v ?? ''}') ?? 0;
  }
}
