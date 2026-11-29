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
}
