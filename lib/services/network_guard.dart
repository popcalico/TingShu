import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'library.dart';

/// 网络类型。只区分到"够用"的程度：
/// 判断"能不能走流量"只需要知道是不是计费网络。
enum NetKind {
  wifi,
  mobile,
  none,
  other,
  unknown;

  static NetKind parse(Object? v) => switch ('$v') {
        'wifi' => NetKind.wifi,
        'mobile' => NetKind.mobile,
        'none' => NetKind.none,
        'other' => NetKind.other,
        _ => NetKind.unknown,
      };
}

/// 网络守卫：决定"现在允不允许联网"。
///
/// 老人机上的真实问题：不小心点开视频/音频，几十兆流量就没了。
/// 所以设置里有一个"只用 WiFi"的开关（默认开），开启后：
/// - 移动数据下**不播放未缓存的回目、不缓存、不预取、不查更新、不上报日志**
/// - 已经存在手机里的音频照常播放（完全离线）
///
/// 类型从原生 `ConnectivityManager` 拿，不靠"能不能连通"猜——
/// 移动数据一样能连通，猜不出来。
class NetworkGuard extends ChangeNotifier {
  NetworkGuard._();
  static final NetworkGuard instance = NetworkGuard._();

  static const _ch = MethodChannel('tingshu/network');
  static const _events = EventChannel('tingshu/network_events');

  NetKind _kind = NetKind.unknown;
  bool _metered = false;
  bool _started = false;

  NetKind get kind => _kind;
  bool get metered => _metered;

  /// 当前是不是"不计费的 WiFi 类网络"。
  /// 以太网算 WiFi；VPN 场景下如果系统只报 other、但没标计费，也按可用来算。
  bool get onWifi =>
      _kind == NetKind.wifi || (_kind == NetKind.other && !_metered);

  bool get offline => _kind == NetKind.none;

  /// 是否被"只用 WiFi"拦住
  bool get blocked => blockedByPolicy(
        wifiOnly: Library.instance.wifiOnly,
        kind: _kind,
        metered: _metered,
      );

  /// 给界面显示的一句话
  String get label => switch (_kind) {
        NetKind.wifi => 'Wi-Fi',
        NetKind.mobile => '移动数据',
        NetKind.none => '没有网络',
        NetKind.other => _metered ? '计费网络' : '其他网络',
        NetKind.unknown => '未知',
      };

  /// 纯函数，方便单测：什么时候该拦。
  ///
  /// - 开关关着 → 永不拦
  /// - 移动数据 → 拦
  /// - 其它类型但计费（部分双卡/物联网卡会报 other）→ 拦
  /// - 未知（还没初始化）→ **不拦**，避免启动瞬间误伤
  static bool blockedByPolicy({
    required bool wifiOnly,
    required NetKind kind,
    required bool metered,
  }) {
    if (!wifiOnly) return false;
    if (kind == NetKind.mobile) return true;
    if (kind == NetKind.other && metered) return true;
    return false;
  }

  Future<void> init() async {
    if (_started) return;
    _started = true;
    try {
      final m = await _ch.invokeMapMethod<String, dynamic>('get');
      if (m != null) _apply(m);
    } catch (e) {
      debugPrint('[net] 读取网络类型失败：$e');
    }
    try {
      _events.receiveBroadcastStream().listen(
        (e) {
          if (e is Map) _apply(e.cast<String, dynamic>());
        },
        onError: (Object e) => debugPrint('[net] 监听失败：$e'),
      );
    } catch (e) {
      debugPrint('[net] 订阅网络变化失败：$e');
    }
  }

  void _apply(Map<String, dynamic> m) {
    final next = NetKind.parse(m['type']);
    final metered = m['metered'] == true;
    if (next == _kind && metered == _metered) return;
    _kind = next;
    _metered = metered;
    debugPrint('[net] ${label}${metered ? "（计费）" : ""}');
    notifyListeners();
  }

  /// 给页面用的统一提示文案
  static const blockedHint = '移动数据下已关闭联网（设置里可改成"随时联网"）。连上 WiFi 再试。';
}

/// 被"只用 WiFi"策略拦下来的网络请求。
///
/// 单独一个类型，是为了让播放器能给出"该连 WiFi 了"的提示，
/// 而不是把它当成普通网络错误说"连不上网"。
class OfflineByPolicy implements Exception {
  const OfflineByPolicy();

  @override
  String toString() => '移动数据下已关闭联网';
}
