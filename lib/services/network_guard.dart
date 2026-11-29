import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'app_log.dart';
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

  String get code => name;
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
///
/// 2026-11-29 修的一课：真机（华为）上"移动数据下照样能播"。
/// 追下去发现判定链有三个会**静默放行**的口子：
/// 1. 只在启动时问一次系统，之后全靠 EventChannel 推送；某些机型切换网络
///    不推事件（或进程被冻结期间丢掉），缓存的旧值就一直是 wifi。
/// 2. 原生侧取不到 capabilities 时返回 `none`，而 `none` 是"不拦"。
///    于是"判不出来"等于"放行"。
/// 3. Dart 侧 `unknown` 也是"不拦"。
/// 现在：每次真正要用网之前 `ensureFresh()` 重新问一遍系统；
/// 问不到就退回**上一次确认过**的类型，而不是当成 WiFi；
/// 每次判定都把依据写进日志，谁拦的、为什么放行，事后能查。
class NetworkGuard extends ChangeNotifier {
  NetworkGuard._();
  static final NetworkGuard instance = NetworkGuard._();

  static const _ch = MethodChannel('tingshu/network');
  static const _events = EventChannel('tingshu/network_events');

  NetKind _kind = NetKind.unknown;
  bool _metered = false;

  /// 系统明确说"不计费"（NET_CAPABILITY_NOT_METERED）。
  /// 只看 `isActiveNetworkMetered` 不够：VPN 场景下它可能报 false。
  bool _notMetered = false;
  bool _vpn = false;

  /// 最近一次**确认**过的类型。拿不到类型时用它兜底，
  /// 而不是默认当成 WiFi 放行。
  NetKind _lastGoodKind = NetKind.unknown;
  bool _lastGoodMetered = false;
  DateTime? _lastGoodAt;

  DateTime? _probedAt;
  bool _started = false;
  bool _probing = false;

  NetKind get kind => _kind;
  bool get metered => _metered;
  bool get notMetered => _notMetered;
  bool get vpn => _vpn;

  /// 当前是不是"不计费的 WiFi 类网络"。
  /// 以太网算 WiFi；VPN 场景下如果系统只报 other、但明确标了不计费，也算可用。
  bool get onWifi =>
      _kind == NetKind.wifi ||
      (_kind == NetKind.other && (_notMetered || !_metered));

  bool get offline => _kind == NetKind.none;

  /// 判定用的类型：当前值优先；判不出来时退回最近一次确认过的。
  /// 从来没确认过（刚启动）才返回 unknown —— 那种情况下面也不拦，
  /// 但播放前会先 `ensureFresh()` 问一次，基本问得到。
  NetKind get effectiveKind => resolveKind(_kind, _lastGoodKind);

  /// 判定用的计费标记，跟 [effectiveKind] 配套
  bool get effectiveMetered =>
      _kind == NetKind.unknown ? _lastGoodMetered : _metered;

  /// 纯函数：判不出来时用上次确认过的类型，别当成 WiFi 一路放行。
  static NetKind resolveKind(NetKind current, NetKind lastGood) =>
      current == NetKind.unknown ? lastGood : current;

  /// 现在走的是不是计费网络（移动数据/计费热点）。
  ///
  /// 给"多下几回"这类可选动作做分寸用：WiFi 下可以下 10 回，
  /// 计费网络下就别那么豪爽。
  bool get onMetered {
    final k = effectiveKind;
    if (k == NetKind.mobile) return true;
    if (k == NetKind.other && effectiveMetered) return true;
    return false;
  }

  /// 是否被"只用 WiFi"拦住
  bool get blocked => blockedByPolicy(
        wifiOnly: Library.instance.wifiOnly,
        kind: effectiveKind,
        metered: effectiveMetered,
      );

  /// "判得准"的拦截：明确是移动数据或计费网络。
  ///
  /// HTTP 层只认这个。类型判不出来（unknown）或彻底没网（none）时不硬拦，
  /// 免得把"其实在 WiFi 上、只是这次没读到类型"的人锁在门外。
  bool get hardBlocked {
    if (!Library.instance.wifiOnly) return false;
    final k = effectiveKind;
    if (k == NetKind.mobile) return true;
    if (k == NetKind.other && effectiveMetered) return true;
    return false;
  }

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
  /// - 未知（还没初始化）→ 不拦，避免启动瞬间误伤。
  ///   真正的兜底在 [effectiveKind]：拿着"上次确认过的类型"来判，
  ///   而不是让 unknown 一路走到这里就放行。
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
    await refresh();
    try {
      _events.receiveBroadcastStream().listen(
        (e) {
          if (e is Map) _apply(e.cast<String, dynamic>(), fromEvent: true);
        },
        onError: (Object e) => debugPrint('[net] 监听失败：$e'),
      );
    } catch (e) {
      debugPrint('[net] 订阅网络变化失败：$e');
    }
  }

  /// 主动问系统一次。失败时**保留**旧值，不清成 unknown——
  /// 一次读失败不该让守卫失去判断力。
  Future<void> refresh() async {
    if (_probing) return;
    _probing = true;
    try {
      final m = await _ch
          .invokeMapMethod<String, dynamic>('get')
          .timeout(const Duration(seconds: 3));
      if (m != null && m.isNotEmpty) _apply(m.cast<String, dynamic>());
    } on TimeoutException {
      AppLog.instance.warn('net.probe.fail', '读取网络类型超时');
    } catch (e) {
      AppLog.instance.warn('net.probe.fail', '读取网络类型失败：$e');
    } finally {
      _probedAt = DateTime.now();
      _probing = false;
    }
  }

  /// 真正要用网之前调一次：超过 [maxAge] 没问过就重新问。
  ///
  /// 为什么要主动问：EventChannel 在部分机型（尤其华为/荣耀的省电策略下）
  /// 切换网络时不一定推事件，光靠推送会拿着旧值判断。
  Future<void> ensureFresh({
    Duration maxAge = const Duration(seconds: 5),
    bool force = false,
  }) async {
    final at = _probedAt;
    if (!force && at != null && DateTime.now().difference(at) < maxAge) return;
    await refresh();
  }

  void _apply(Map<String, dynamic> m, {bool fromEvent = false}) {
    final next = NetKind.parse(m['type']);
    final metered = m['metered'] == true;
    final notMetered = m['notMetered'] == true;
    final vpn = m['vpn'] == true;

    if (next != NetKind.unknown) {
      _lastGoodKind = next;
      _lastGoodMetered = metered;
      _lastGoodAt = DateTime.now();
    }

    final changed = next != _kind || metered != _metered;
    _kind = next;
    _metered = metered;
    _notMetered = notMetered;
    _vpn = vpn;

    if (changed) {
      debugPrint('[net] ${label}${metered ? "（计费）" : ""}');
      // 网络一变就记一笔：老人说"没拦住"时，这是第一手证据
      AppLog.instance.event(
        'net.state',
        '网络：$label${vpn ? "（VPN）" : ""}',
        data: {
          'type': next.code,
          'metered': metered,
          'notMetered': notMetered,
          'vpn': vpn,
          'wifiOnly': Library.instance.wifiOnly,
          if (fromEvent) 'from': 'event',
        },
      );
      notifyListeners();
    }
  }

  /// 上次确认过类型是多久以前（秒）。判不出来时用它说明"这个兜底有多旧"。
  int? get lastGoodAgoSec {
    final at = _lastGoodAt;
    if (at == null) return null;
    return DateTime.now().difference(at).inSeconds;
  }

  /// 给日志/诊断用的一行字，别太长
  String get snapshot {
    final eff = effectiveKind;
    return 'type=${_kind.code}${eff != _kind ? "(上次:${eff.code})" : ""} '
        'metered=$_metered wifiOnly=${Library.instance.wifiOnly} '
        'blocked=$blocked${vpn ? " vpn" : ""}';
  }

  /// 判定依据写进日志。只在"要不要联网"的岔路口调，不是每帧都调。
  void logDecision(String where) {
    AppLog.instance.event('net.decision', '$where：${blocked ? "按设置不联网" : "允许联网"}',
        data: {
          'where': where,
          'type': _kind.code,
          'eff': effectiveKind.code,
          'metered': _metered,
          'notMetered': _notMetered,
          'vpn': _vpn,
          'wifiOnly': Library.instance.wifiOnly,
          'blocked': blocked,
          'lastGoodSec': lastGoodAgoSec,
        });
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
