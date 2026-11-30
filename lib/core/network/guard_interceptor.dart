import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../../services/network_guard.dart';

/// 最后一道闸：直接卡在 HTTP 层。
///
/// 页面级的拦截是"记得写就拦得住"，将来谁加个新页面忘了判断，
/// 流量就漏出去了。这个拦截器挂在所有走公网的 Dio 上，
/// 就算页面忘了看 `NetworkGuard`，请求也发不出去。
///
/// 只拦**判得准**的情况（明确是移动数据/计费网络）。
/// 判不出类型时不在这里硬拦——那种时候页面级还有提示，
/// 而 HTTP 层一刀切会让"其实在 WiFi 上"的用户整个 App 都用不了。
/// 宁可漏一点，不能把人锁死在门外。
class NetGuardInterceptor extends Interceptor {
  const NetGuardInterceptor({this.name = 'net'});

  /// 出错信息里留个标记，方便排查是哪一层拦的
  final String name;

  @override
  Future<void> onRequest(
    RequestOptions options,
    RequestInterceptorHandler handler,
  ) async {
    try {
      // 每次真的要联网都重新问系统一遍（1 秒内的并发请求共用一次结果）。
      // 原来是 5 秒：网络刚切过去的那几秒会拿着旧值判断，
      // 界面就显示"还是之前的网络"，看起来像没生效。
      await NetworkGuard.instance.ensureFresh(
        maxAge: const Duration(seconds: 1),
      );
    } catch (e) {
      debugPrint('[net] 拦截器取网络类型失败：$e');
    }
    final g = NetworkGuard.instance;
    if (g.hardBlocked) {
      g.logDecision('HTTP 拦截 ${options.uri.host}');
      handler.reject(
        DioException(
          requestOptions: options,
          error: const OfflineByPolicy(),
          type: DioExceptionType.connectionError,
          message: '移动数据下已按设置关闭联网（$name）',
        ),
        true,
      );
      return;
    }
    handler.next(options);
  }
}
