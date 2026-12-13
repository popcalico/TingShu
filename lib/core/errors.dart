import 'package:dio/dio.dart';

/// 把异常翻译成一句人话。
///
/// 之前各个页面都是 `'$e'.replaceFirst('Exception: ', '')`，于是界面上会出现
/// `DioException [connection timeout]: The request connection took longer than
/// 0:00:12.000000 and it was aborted...` —— 老人和家属看不懂，还以为是 App 坏了。
///
/// 只做三件事：网络问题说"连不上"、权限问题说"没权限"、其余压到一行。
String friendlyError(Object e) {
  if (e is DioException) {
    switch (e.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
      case DioExceptionType.connectionError:
        return '连不上服务器，检查一下网络';
      case DioExceptionType.badResponse:
        final code = e.response?.statusCode ?? 0;
        if (code == 401) return '这台手机的令牌不对，用不了服务器功能';
        if (code == 403) return '没有权限：这台设备不在你的家庭里';
        if (code == 404) return '服务器上找不到（设备可能还没上报过）';
        if (code == 429) return '操作太频繁，等一会儿再试';
        if (code == 507) return '服务器空间不足，暂时不能上报';
        return '服务器返回错误（$code）';
      case DioExceptionType.cancel:
        return '已取消';
      default:
        break;
    }
    return '网络请求失败，稍后再试';
  }
  final s = '$e'.replaceFirst('Exception: ', '');
  return s.length > 120 ? '${s.substring(0, 120)}…' : s;
}
