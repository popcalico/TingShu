import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/network/guard_interceptor.dart';
import 'app_log.dart';
import 'log_reporter.dart';
import 'network_guard.dart';

/// 家庭：远程恢复、推送、看日志的前提。
///
/// 规则（服务端执行，客户端只是带着凭据说话）：
/// - 只能管理**本家庭**的设备
/// - 没有家庭 → 看不到服务器上的任何日志
/// - 超级管理员（我这台）例外：跨家庭全权，设备号只在服务器上，不进安装包
///
/// 凭据放在 SharedPreferences（`ts_family_id` / `ts_family_key`），
/// 不写进源码、也不在界面上显示（除了家庭码——那是给家人用的）。
class Family extends ChangeNotifier {
  Family._();
  static final Family instance = Family._();

  static const _kId = 'ts_family_id';
  static const _kKey = 'ts_family_key';

  String _familyId = '';
  String _key = '';
  String _role = '';
  String _name = '';
  String _code = '';
  bool _super = false;
  bool _hasFamily = false;
  bool _busy = false;
  String _lastError = '';
  List<FamilyMember> _members = const [];

  String get familyId => _familyId;
  String get key => _key;
  String get role => _role;
  String get familyName => _name;
  String get code => _code;
  bool get isSuper => _super;
  bool get hasFamily => _hasFamily;
  bool get busy => _busy;
  String get lastError => _lastError;
  List<FamilyMember> get members => _members;

  /// 有没有管理权限（家庭成员或超管）
  bool get canManage => _super || _hasFamily;

  final Dio _dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 12),
    receiveTimeout: const Duration(seconds: 20),
    validateStatus: (s) => s != null && s < 500,
  ))..interceptors.add(const NetGuardInterceptor(name: 'family'));

  /// 管理类请求统一带的头（日志页/远程页/推送/名录同步都用它）
  Map<String, String> headers() {
    final h = <String, String>{'X-TS-Token': LogReporter.token};
    if (_familyId.isNotEmpty) h['X-TS-Family'] = _familyId;
    if (_key.isNotEmpty) h['X-TS-Family-Key'] = _key;
    final dev = AppLog.instance.deviceId;
    if (dev.isNotEmpty) h['X-TS-Device'] = dev;
    final code = AppLog.instance.versionCode;
    if (code > 0) h['X-TS-Version'] = '$code';
    return h;
  }

  Future<void> load() async {
    try {
      final sp = await SharedPreferences.getInstance();
      _familyId = sp.getString(_kId) ?? '';
      _key = sp.getString(_kKey) ?? '';
    } catch (_) {}
    if (!LogReporter.hasToken) {
      _lastError = '这个安装包没有配置日志令牌，家庭功能不可用';
      notifyListeners();
      return;
    }
    await refresh();
  }

  /// 问服务器"我是谁"：是不是超管、有没有家庭、成员有谁
  Future<void> refresh() async {
    if (!LogReporter.hasToken) return;
    if (NetworkGuard.instance.blocked) return;
    try {
      final res = await _dio.get<dynamic>(
        '${LogReporter.base}/family/me',
        options: Options(headers: headers()),
      );
      final body = res.data is Map ? (res.data as Map) : null;
      if (body == null || body['ok'] != true) {
        _lastError = '取家庭信息失败（HTTP ${res.statusCode}）';
        notifyListeners();
        return;
      }
      _super = body['super'] == true;
      _hasFamily = body['hasFamily'] == true;
      _role = '${body['role'] ?? ''}';
      _name = '${body['name'] ?? ''}';
      _code = '${body['code'] ?? ''}';
      final famId = '${body['familyId'] ?? ''}';
      if (famId.isNotEmpty) _familyId = famId;
      final raw = body['members'];
      _members = raw is List
          ? raw
              .whereType<Map>()
              .map((e) => FamilyMember.fromJson(e.cast<String, dynamic>()))
              .toList()
          : const [];
      _lastError = '';
      await _save();
    } catch (e) {
      _lastError = '$e'.replaceFirst('Exception: ', '');
    }
    notifyListeners();
  }

  Future<bool> create(String name) async {
    if (!LogReporter.hasToken) return false;
    _busy = true;
    notifyListeners();
    try {
      final res = await _dio.post<dynamic>(
        '${LogReporter.base}/family/create',
        data: jsonEncode({
          'deviceId': AppLog.instance.deviceId,
          // 注意：这里传的是**本机设备名**（不是家庭名）。
          // 之前把家庭名写进 deviceName，结果我的设备在家庭里叫「老王太太家」。
          'deviceLabel': AppLog.instance.deviceName,
          'name': name.isEmpty ? '我的家' : name,
        }),
        options: Options(headers: headers()),
      );
      final body = res.data is Map ? (res.data as Map) : null;
      if (res.statusCode == 200 && body != null && body['ok'] == true) {
        _familyId = '${body['familyId'] ?? ''}';
        _key = '${body['key'] ?? ''}';
        _code = '${body['code'] ?? ''}';
        _name = '${body['name'] ?? ''}';
        _role = 'owner';
        _hasFamily = true;
        _lastError = '';
        await _save();
        await refresh();
        return true;
      }
      _lastError = body != null && body['error'] == 'already_in_family'
          ? '这台手机已经在某个家庭里了'
          : '创建失败（HTTP ${res.statusCode}）';
    } catch (e) {
      _lastError = '$e'.replaceFirst('Exception: ', '');
    } finally {
      _busy = false;
      notifyListeners();
    }
    return false;
  }

  Future<bool> join(String code) async {
    if (!LogReporter.hasToken) return false;
    _busy = true;
    notifyListeners();
    try {
      final res = await _dio.post<dynamic>(
        '${LogReporter.base}/family/join',
        data: jsonEncode({
          'code': code.trim(),
          'deviceId': AppLog.instance.deviceId,
          'deviceLabel': AppLog.instance.deviceName,   // 不再写死"我"
        }),
        options: Options(headers: headers()),
      );
      final body = res.data is Map ? (res.data as Map) : null;
      if (res.statusCode == 200 && body != null && body['ok'] == true) {
        _familyId = '${body['familyId'] ?? ''}';
        _key = '${body['key'] ?? ''}';
        _name = '${body['name'] ?? ''}';
        _role = '${body['role'] ?? 'admin'}';
        _hasFamily = true;
        _lastError = '';
        await _save();
        await refresh();
        return true;
      }
      if (body != null && body['error'] == 'too_many_attempts') {
        final left = (body['retryAfterSec'] as num?)?.toInt() ?? 60;
        _lastError = '家庭码输错太多次，$left 秒后再试';
      } else if (body != null && body['error'] == 'code_not_found') {
        _lastError = '家庭码不对，再和家里人对一下';
      } else {
        _lastError = '加入失败（HTTP ${res.statusCode}）';
      }
    } catch (e) {
      _lastError = '$e'.replaceFirst('Exception: ', '');
    } finally {
      _busy = false;
      notifyListeners();
    }
    return false;
  }

  /// 还没归属任何家庭的设备（家属"把家人加进来"时选）
  Future<List<RemoteDevice>> candidates() async {
    if (!LogReporter.hasToken) return const [];
    try {
      final res = await _dio.get<dynamic>(
        '${LogReporter.base}/family/candidates',
        options: Options(headers: headers()),
      );
      final body = res.data is Map ? (res.data as Map) : null;
      if (res.statusCode == 200 && body != null && body['devices'] is List) {
        return (body['devices'] as List)
            .whereType<Map>()
            .map((e) => RemoteDevice.fromJson(e.cast<String, dynamic>()))
            .toList();
      }
    } catch (_) {}
    return const [];
  }

  Future<bool> addDevice(String deviceId, {String name = ''}) async {
    if (!canManage) {
      _lastError = '还没有家庭，或者这台手机没有管理权限';
      notifyListeners();
      return false;
    }
    try {
      final res = await _dio.post<dynamic>(
        '${LogReporter.base}/family/addDevice',
        data: jsonEncode({'device': deviceId.trim(), 'role': 'member', 'name': name}),
        options: Options(headers: headers()),
      );
      final body = res.data is Map ? (res.data as Map) : null;
      if (res.statusCode == 200 && body != null && body['ok'] == true) {
        await refresh();
        return true;
      }
      _lastError = '添加失败（HTTP ${res.statusCode}）';
    } catch (e) {
      _lastError = '$e'.replaceFirst('Exception: ', '');
    }
    notifyListeners();
    return false;
  }

  Future<bool> removeDevice(String deviceId) async {
    try {
      final res = await _dio.post<dynamic>(
        '${LogReporter.base}/family/removeDevice',
        data: jsonEncode({'device': deviceId}),
        options: Options(headers: headers()),
      );
      final body = res.data is Map ? (res.data as Map) : null;
      if (res.statusCode == 200 && body != null && body['ok'] == true) {
        await refresh();
        return true;
      }
      _lastError = '移除失败（HTTP ${res.statusCode}）';
    } catch (e) {
      _lastError = '$e'.replaceFirst('Exception: ', '');
    }
    notifyListeners();
    return false;
  }

  Future<bool> leave() async {
    try {
      final res = await _dio.post<dynamic>(
        '${LogReporter.base}/family/leave',
        data: jsonEncode({'device': AppLog.instance.deviceId}),
        options: Options(headers: headers()),
      );
      final body = res.data is Map ? (res.data as Map) : null;
      if (res.statusCode == 200 && body != null && body['ok'] == true) {
        _familyId = '';
        _key = '';
        _role = '';
        _code = '';
        _name = '';
        _hasFamily = false;
        _members = const [];
        await _save();
        notifyListeners();
        return true;
      }
      if (body != null && body['error'] == 'not_in_family') {
        // 服务端说"你不在这家里"——本地也清掉，当成已退出
        _familyId = '';
        _key = '';
        _role = '';
        _code = '';
        _name = '';
        _hasFamily = false;
        _members = const [];
        await _save();
        notifyListeners();
        return true;
      }
      _lastError = '退出失败（HTTP ${res.statusCode}）';
    } catch (e) {
      _lastError = '$e'.replaceFirst('Exception: ', '');
    }
    notifyListeners();
    return false;
  }

  Future<void> _save() async {
    try {
      final sp = await SharedPreferences.getInstance();
      if (_familyId.isEmpty) {
        await sp.remove(_kId);
        await sp.remove(_kKey);
      } else {
        await sp.setString(_kId, _familyId);
        await sp.setString(_kKey, _key);
      }
    } catch (_) {}
  }

  /// 清除数据时用
  void resetForWipe() {
    _familyId = '';
    _key = '';
    _role = '';
    _name = '';
    _code = '';
    _hasFamily = false;
    _members = const [];
  }
}

class FamilyMember {
  final String deviceId;
  final String role;
  final String name;
  final int addedAt;

  const FamilyMember({
    required this.deviceId,
    required this.role,
    required this.name,
    required this.addedAt,
  });

  factory FamilyMember.fromJson(Map<String, dynamic> m) => FamilyMember(
        deviceId: '${m['deviceId'] ?? ''}',
        role: '${m['role'] ?? 'member'}',
        name: '${m['name'] ?? ''}',
        addedAt: (m['addedAt'] as num?)?.toInt() ?? 0,
      );

  String get roleText => switch (role) {
        'owner' => '管理员（创建者）',
        'admin' => '管理员',
        _ => '家人设备',
      };

  /// 界面上不显示完整设备号（超管身份靠它保密，顺手都一视同仁）
  String get shortId => deviceId.length <= 10 ? deviceId : '${deviceId.substring(0, 6)}…';
}
