import 'package:flutter/material.dart';

import '../core/theme/ting_theme.dart';
import '../models/ting.dart';
import '../services/app_log.dart';
import '../services/cache/cache_engine.dart';
import '../services/device_stats.dart';
import '../services/library.dart';
import '../services/log_reporter.dart';
import '../services/network_guard.dart';
import '../widgets/common.dart';

/// 一条日志的"进阶内容"。
///
/// 平时列表里只显示一行摘要（时间 / 级别 / 一句话），点进来才看这些：
/// 设备装的是哪一版、占了多大存储、缓存了哪几本书的哪几回、
/// 以及这条日志带的所有字段（不截断）。
///
/// 为什么把"设备体检"挂在日志详情里而不是单独做一页：
/// 家属真正的动作是"看一条可疑的日志 → 想知道当时是什么环境"，
/// 分两个页面他得来回跳，还容易把版本和日志对错。
class LogDetailPage extends StatelessWidget {
  final LogEntry entry;

  /// 远程设备的体检信息（看本机日志时为 null，用本地实时值）
  final RemoteDevice? device;

  /// 远程设备名（显示在标题上）
  final String? deviceLabel;

  const LogDetailPage({
    super.key,
    required this.entry,
    this.device,
    this.deviceLabel,
  });

  @override
  Widget build(BuildContext context) {
    final remote = device != null;
    final stats = device?.stats;
    final localCache = CacheEngine.instance;

    // 本机：现场取一次（缓存目录、书架都是实时的）
    final liveBooks = remote ? DeviceStats.booksOf(stats) : _localBooks();

    final verName = remote
        ? ('${stats?['versionName'] ?? device!.versionName}')
        : AppLog.instance.versionName;
    final verCode = remote
        ? DeviceStats.intOf(stats, 'versionCode')
        : AppLog.instance.versionCode;
    final model = remote ? ('${stats?['model'] ?? device!.model}') : AppLog.instance.model;
    final maker = remote ? '${stats?['manufacturer'] ?? ''}' : AppLog.instance.manufacturer;
    final sdk = remote ? DeviceStats.intOf(stats, 'sdk') : AppLog.instance.sdk;
    final cacheBytes = remote ? DeviceStats.intOf(stats, 'cacheBytes') : localCache.usedBytes;
    final cacheLimit = remote
        ? DeviceStats.intOf(stats, 'cacheLimit')
        : localCache.limitBytes;
    final cacheCount = remote ? DeviceStats.intOf(stats, 'cacheCount') : localCache.cachedTotal;
    final shelf = remote ? DeviceStats.intOf(stats, 'shelfCount') : Library.instance.shelf.length;
    final updatedAt = remote ? DeviceStats.intOf(stats, 'at') : 0;

    final t = entry.at;
    final when = '${t.year}-${_p2(t.month)}-${_p2(t.day)} '
        '${_p2(t.hour)}:${_p2(t.minute)}:${_p2(t.second)}';

    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            TingBar(title: deviceLabel == null ? '日志详情' : '日志详情 · $deviceLabel'),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(T.pagePad, 0, T.pagePad, 24),
                children: [
                  _card(
                    title: '这条日志',
                    rows: [
                      ('时间', when),
                      ('级别', entry.level.label),
                      ('类型', entry.kind),
                      ('内容', entry.message),
                      if (entry.data != null && entry.data!.isNotEmpty)
                        ('字段', entry.data!.entries
                            .map((x) => '${x.key} = ${x.value}')
                            .join('\n')),
                    ],
                  ),
                  const SizedBox(height: 14),
                  _card(
                    title: remote ? '这台手机的版本' : '本机版本',
                    rows: [
                      ('App 版本', '$verName${verCode > 0 ? ' (${verCode})' : ''}'),
                      ('机型', model.isEmpty ? '未知' : '$maker $model'.trim()),
                      ('安卓 API', sdk > 0 ? '$sdk' : '未知'),
                      if (remote) ('设备号', device!.deviceId),
                      if (remote && updatedAt > 0)
                        ('体检时间', _fmtMs(updatedAt)),
                    ],
                  ),
                  const SizedBox(height: 14),
                  _card(
                    title: remote ? '这台手机的存储' : '本机存储',
                    rows: [
                      (
                        '缓存占用',
                        cacheLimit > 0
                            ? '${fmtBytes(cacheBytes)} / ${fmtBytes(cacheLimit)}'
                            : fmtBytes(cacheBytes)
                      ),
                      ('缓存回数', '$cacheCount 回'),
                      ('书架', '$shelf 部'),
                      if (!remote) ('网络', NetworkGuard.instance.label),
                      if (!remote) ('只用 WiFi', Library.instance.wifiOnly ? '开' : '关'),
                    ],
                  ),
                  const SizedBox(height: 14),
                  _card(
                    title: '缓存了什么（共 ${liveBooks.length} 部）',
                    rows: const [],
                    child: liveBooks.isEmpty
                        ? const Padding(
                            padding: EdgeInsets.only(top: 6),
                            child: Text('还没有缓存任何内容',
                                style: TextStyle(fontSize: 16, color: TingColors.muted)),
                          )
                        : Column(
                            children: [
                              for (final b in liveBooks)
                                Padding(
                                  padding: const EdgeInsets.only(top: 10),
                                  child: Row(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Expanded(
                                        child: Text(
                                          '《${b['title'] ?? ''}》',
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                              fontSize: 17, height: 1.35,
                                              fontWeight: FontWeight.w600),
                                        ),
                                      ),
                                      const SizedBox(width: 10),
                                      Text(
                                        '${DeviceStats.intOf(b, 'cached')}'
                                        '${DeviceStats.intOf(b, 'total') > 0 ? '/${DeviceStats.intOf(b, 'total')}' : ''} 回'
                                        '　${fmtBytes(DeviceStats.intOf(b, 'bytes'))}',
                                        style: const TextStyle(
                                            fontSize: 15, color: TingColors.muted),
                                      ),
                                    ],
                                  ),
                                ),
                            ],
                          ),
                  ),
                  if (remote) ...[
                    const SizedBox(height: 10),
                    Text(
                      '这些数字是那台手机最近一次上报日志时带过来的，'
                      '不是现在的实时值。',
                      style: TextStyle(fontSize: 14, height: 1.5, color: TingColors.muted),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<Map<String, dynamic>> _localBooks() {
    final out = <Map<String, dynamic>>[];
    for (final b in CacheEngine.instance.byBook()) {
      final src = b['source'];
      final source = src is TingSource ? src : TingSource.bili;
      final item = Library.instance.find(source, '${b['bookId'] ?? ''}');
      out.add({
        ...b,
        'total': item?.book.chapters.length ?? 0,
      });
    }
    return out;
  }

  Widget _card({
    required String title,
    required List<(String, String)> rows,
    Widget? child,
  }) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: TingColors.surface,
        borderRadius: BorderRadius.circular(T.radius),
        border: Border.all(color: TingColors.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title,
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
          const SizedBox(height: 10),
          for (final r in rows)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 84,
                    child: Text(r.$1,
                        style: const TextStyle(fontSize: 15, color: TingColors.muted)),
                  ),
                  Expanded(
                    child: SelectableText(
                      r.$2,
                      style: const TextStyle(fontSize: 16, height: 1.45),
                    ),
                  ),
                ],
              ),
            ),
          if (child != null) child,
        ],
      ),
    );
  }

  static String _p2(int v) => v.toString().padLeft(2, '0');

  static String _fmtMs(int ms) {
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    return '${d.year}-${_p2(d.month)}-${_p2(d.day)} ${_p2(d.hour)}:${_p2(d.minute)}';
  }
}
