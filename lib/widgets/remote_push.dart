import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';

import '../core/network/guard_interceptor.dart';
import '../core/theme/ting_theme.dart';
import '../models/ting.dart';
import '../services/app_log.dart';
import '../services/family.dart';
import '../services/log_reporter.dart';
import '../services/network_guard.dart';
import 'common.dart';

/// 把"正在播的这本书"推到另一台手机。
///
/// 场景：家属自己试听觉得好，想直接让老人那台开始听；或者老人手机停在别的书上，
/// 家属想把它拉回这一本。
///
/// 为什么把回目一起发过去：对方书架里可能没有这本书，只给 id 它没法加载，
/// 也不该让它自己联网去搜（流量 + 搜错书）。带上整份回目，
/// 对方收到就能直接入库、开播。
///
/// 只在测试线显示（1.1.41），标准线的播放页不出现这个按钮——
/// 老人误触到"推到别的手机"没有意义。
Future<void> showRemotePush(
  BuildContext context, {
  required TingBook book,
  required int chapterIndex,
  required int positionMs,
}) async {
  if (!LogReporter.hasToken) {
    showTip(context, '这个安装包没有配置日志令牌，用不了远程推送');
    return;
  }
  if (NetworkGuard.instance.blocked) {
    showTip(context, '这里是移动数据，已按设置不联网。连上 WiFi 再推。',
        duration: const Duration(seconds: 5));
    return;
  }

  final dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 8),
    receiveTimeout: const Duration(seconds: 15),
    headers: Family.instance.headers(),
  ))..interceptors.add(const NetGuardInterceptor(name: 'push'));

  List<RemoteDevice> devices;
  try {
    devices = await LogReporter.instance.listDevices();
  } catch (e) {
    if (!context.mounted) return;
    showTip(context, '连不上服务器：${'$e'.replaceFirst('Exception: ', '')}');
    return;
  }
  final others = devices.where((d) => d.deviceId != AppLog.instance.deviceId).toList();
  if (!context.mounted) return;
  if (others.isEmpty) {
    showTip(context, '没有别的手机可推。老人那台装好 App 并联网后会出现。',
        duration: const Duration(seconds: 5));
    return;
  }

  final target = await showDialog<RemoteDevice>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('推到哪台手机？', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
      content: SizedBox(
        width: double.maxFinite,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '会推送：《${book.title}》第 ${chapterIndex + 1} 回'
              '${positionMs > 5000 ? '（${_hms(positionMs)} 处）' : ''}',
              style: const TextStyle(fontSize: 15, height: 1.5, color: TingColors.muted),
            ),
            const SizedBox(height: 12),
            for (final d in others)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(
                  d.deviceName.isNotEmpty ? d.deviceName : d.model,
                  style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w600),
                ),
                subtitle: Text(
                  '${d.model.isEmpty ? '未知机型' : d.model}'
                  '${d.versionName.isEmpty ? '' : ' · ${d.versionName}'}',
                  style: const TextStyle(fontSize: 14),
                ),
                trailing: const Icon(Icons.send_rounded, color: TingColors.primary),
                onTap: () => Navigator.pop(ctx, d),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
      ],
    ),
  );
  if (target == null || !context.mounted) return;

  try {
    await dio.put<dynamic>(
      '${LogReporter.base}/remote',
      data: jsonEncode({
        'device': target.deviceId,
        'action': 'resume',
        'book': book.toJson(),
        'chapterIndex': chapterIndex,
        'positionMs': positionMs,
        'note': '推送：${book.title}',
      }),
    );
    AppLog.instance.event('remote.push', '推送《${book.title}》到 ${target.deviceName}',
        data: {'to': target.deviceId, 'ch': chapterIndex + 1});
    if (!context.mounted) return;
    showTip(context, '已推送，对方手机上大约 10 秒后开始', duration: const Duration(seconds: 5));
  } catch (e) {
    if (!context.mounted) return;
    showTip(context, '推送失败：${'$e'.replaceFirst('Exception: ', '')}');
  }
}

String _hms(int ms) {
  final d = Duration(milliseconds: ms);
  final h = d.inHours;
  final m = d.inMinutes % 60;
  final s = d.inSeconds % 60;
  final mm = m.toString().padLeft(2, '0');
  final ss = s.toString().padLeft(2, '0');
  return h > 0 ? '$h:$mm:$ss' : '$m:$ss';
}
