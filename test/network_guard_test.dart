import 'package:flutter_test/flutter_test.dart';
import 'package:tingshu/services/network_guard.dart';

/// 这套判断决定了"移动数据下会不会偷偷走流量"，必须钉死。
void main() {
  group('只用 WiFi 的拦截规则', () {
    test('开关打开：移动数据一律拦', () {
      expect(
        NetworkGuard.blockedByPolicy(
          wifiOnly: true,
          kind: NetKind.mobile,
          metered: true,
        ),
        isTrue,
      );
    });

    test('开关打开：Wi-Fi 不拦', () {
      expect(
        NetworkGuard.blockedByPolicy(
          wifiOnly: true,
          kind: NetKind.wifi,
          metered: false,
        ),
        isFalse,
      );
    });

    test('开关打开：计费的其他网络（双卡/物联网卡）也拦', () {
      expect(
        NetworkGuard.blockedByPolicy(
          wifiOnly: true,
          kind: NetKind.other,
          metered: true,
        ),
        isTrue,
      );
      // 不计费的 other（如 VPN 只报 other）放行
      expect(
        NetworkGuard.blockedByPolicy(
          wifiOnly: true,
          kind: NetKind.other,
          metered: false,
        ),
        isFalse,
      );
    });

    test('开关关掉：什么都不拦', () {
      for (final k in NetKind.values) {
        expect(
          NetworkGuard.blockedByPolicy(wifiOnly: false, kind: k, metered: true),
          isFalse,
          reason: '用户主动关掉开关后不应再拦 $k',
        );
      }
    });

    test('还没拿到网络类型时不能误伤（启动瞬间）', () {
      expect(
        NetworkGuard.blockedByPolicy(
          wifiOnly: true,
          kind: NetKind.unknown,
          metered: false,
        ),
        isFalse,
      );
    });

    test('完全没网不算"被策略拦"，让底层报正常的网络错误', () {
      expect(
        NetworkGuard.blockedByPolicy(
          wifiOnly: true,
          kind: NetKind.none,
          metered: false,
        ),
        isFalse,
      );
    });

    test('类型解析容错', () {
      expect(NetKind.parse('wifi'), NetKind.wifi);
      expect(NetKind.parse('mobile'), NetKind.mobile);
      expect(NetKind.parse('none'), NetKind.none);
      expect(NetKind.parse('other'), NetKind.other);
      expect(NetKind.parse('怪东西'), NetKind.unknown);
      expect(NetKind.parse(null), NetKind.unknown);
    });
  });

  group('判不出来时不能当成 WiFi 放行', () {
    // 2026-11-29 真机 bug：华为上"移动数据下照样能播"。
    // 根因之一是读不到类型时按 unknown 处理，而 unknown 是放行的。
    // 现在的规则：用上次确认过的类型兜底。
    test('这次读失败 → 用上次确认的移动数据，照样拦', () {
      final eff = NetworkGuard.resolveKind(NetKind.unknown, NetKind.mobile);
      expect(eff, NetKind.mobile);
      expect(
        NetworkGuard.blockedByPolicy(wifiOnly: true, kind: eff, metered: true),
        isTrue,
      );
    });

    test('这次读失败 → 上次确认是 WiFi，放行（不做过头）', () {
      final eff = NetworkGuard.resolveKind(NetKind.unknown, NetKind.wifi);
      expect(eff, NetKind.wifi);
      expect(
        NetworkGuard.blockedByPolicy(wifiOnly: true, kind: eff, metered: false),
        isFalse,
      );
    });

    test('读得到类型时不用兜底', () {
      expect(NetworkGuard.resolveKind(NetKind.wifi, NetKind.mobile), NetKind.wifi);
      expect(NetworkGuard.resolveKind(NetKind.mobile, NetKind.wifi), NetKind.mobile);
      expect(NetworkGuard.resolveKind(NetKind.none, NetKind.mobile), NetKind.none);
    });

    test('从没确认过（冷启动）→ 还是 unknown，等问系统', () {
      expect(
        NetworkGuard.resolveKind(NetKind.unknown, NetKind.unknown),
        NetKind.unknown,
      );
    });
  });
}
