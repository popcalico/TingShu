import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';

import '../core/network/guard_interceptor.dart';
import '../core/theme/ting_theme.dart';
import '../services/device_stats.dart';
import '../services/family.dart';
import '../services/log_reporter.dart';
import '../services/network_guard.dart';
import '../services/remote_service.dart';
import '../widgets/common.dart';

/// 家属用的"远程拉回来"。
///
/// 场景：老人误触，跳到别的书 / 跳到第 80 回 / 把进度拖没了，
/// 电话里教他点回去不现实。这里挑一个"误触之前"的时间点，一键让他回到那儿。
///
/// 两屏：
/// 1. 设备列表（谁在线、什么版本、现在在听什么）
/// 2. 某台设备的"最近听过的时间线"，每行右边一个「恢复到这儿」
class RemotePage extends StatefulWidget {
  const RemotePage({super.key});

  @override
  State<RemotePage> createState() => _RemotePageState();
}

class _RemotePageState extends State<RemotePage> {
  final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 8),
      receiveTimeout: const Duration(seconds: 12),
      headers: Family.instance.headers(),
    ),
  )..interceptors.add(const NetGuardInterceptor(name: 'remote-admin'));

  bool _loading = true;
  String? _error;
  List<RemoteDevice> _devices = const [];

  RemoteDevice? _selected;
  List<Map<String, dynamic>> _history = const [];
  Map<String, dynamic>? _state;
  Map<String, dynamic>? _command;
  bool _loadingHistory = false;
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _loadDevices();
    // 5 秒刷一次：家属在这页上等的时候，能看见老人手机的真实进展
    _tick = Timer.periodic(const Duration(seconds: 5), (_) {
      if (_selected != null) _loadHistory(silent: true);
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  /// 没有家庭（也不是超管）时，服务端不会给任何日志/状态；
  /// 与其显示"HTTP 403"，不如直接告诉他去创建或加入家庭。
  bool get _needFamily => !Family.instance.canManage;

  Future<void> _loadDevices() async {
    if (_needFamily) {
      setState(() {
        _loading = false;
        _error = '远程恢复需要家庭：先创建或加入家庭，才能看到家里那台手机。\n'
            '（设置 → 家庭）';
      });
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    if (!LogReporter.hasToken) {
      setState(() {
        _loading = false;
        _error = '这个安装包没有配置日志令牌，远程功能不可用。'
            '自己编译的版本请加 --dart-define=TS_LOG_TOKEN=…';
      });
      return;
    }
    try {
      final list = await LogReporter.instance.listDevices();
      if (!mounted) return;
      setState(() {
        _devices = list;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = NetworkGuard.instance.blocked
            ? '现在是移动数据，已按设置不联网。连上 WiFi 再看。'
            : '连不上服务器：$e';
        _loading = false;
      });
    }
  }

  Future<void> _loadHistory({bool silent = false}) async {
    final d = _selected;
    if (d == null) return;
    if (!silent) setState(() => _loadingHistory = true);
    try {
      final res = await _dio.get<dynamic>(
        '${RemoteService.base}/state',
        queryParameters: {'device': d.deviceId},
      );
      final body = _asMap(res.data);
      final hist = (body?['history'] as List?) ?? const [];
      final rows = hist.whereType<Map>().map((e) => e.cast<String, dynamic>()).toList();
      // 服务器按时间正序存，界面要"最近的在上"
      final desc = rows.reversed.toList();

      Map<String, dynamic>? cmd;
      try {
        final r2 = await _dio.get<dynamic>(
          '${RemoteService.base}/remote',
          queryParameters: {'device': d.deviceId},
        );
        cmd = _asMap(_asMap(r2.data)?['command']);
      } catch (_) {}

      if (!mounted) return;
      setState(() {
        _history = desc;
        _state = _asMap(body?['state']);
        _command = cmd;
        _loadingHistory = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingHistory = false;
        if (!silent) _error = '$e';
      });
    }
  }

  Future<void> _send(Map<String, dynamic> state, {String action = 'resume'}) async {
    final d = _selected;
    if (d == null) return;
    try {
      await _dio.put<dynamic>(
        '${RemoteService.base}/remote',
        data: jsonEncode({
          'device': d.deviceId,
          'action': action,
          'book': {
            'id': '${state['bookId'] ?? ''}',
            'source': '${state['source'] ?? ''}',
            'title': '${state['title'] ?? ''}',
          },
          'chapterIndex': state['chapterIndex'] ?? 0,
          'positionMs': state['positionMs'] ?? 0,
          'note': action == 'pause' ? '家属远程暂停' : '家属远程恢复',
        }),
      );
      if (!mounted) return;
      showTip(
        context,
        action == 'pause'
            ? '已下发「暂停」，老人手机上大约 10 秒内生效'
            : '已下发，大约 10 秒内回到这个位置',
        duration: const Duration(seconds: 5),
      );
      unawaited(_loadHistory(silent: true));
    } catch (e) {
      if (!mounted) return;
      showTip(context, '下发失败：${'$e'.replaceFirst('Exception: ', '')}',
          duration: const Duration(seconds: 6));
    }
  }

  /// 推送指定的一本书：从这台手机的**书架清单**里挑（1.1.41 起随心跳上报）。
  ///
  /// 原来只能推"最近听过"里的书，家属想换一本没听过的就没路走。
  Future<void> _pickBookToPush() async {
    final d = _selected;
    if (d == null) return;
    final shelf = DeviceStats.shelfOf(d.stats);
    if (shelf.isEmpty) {
      showTip(
        context,
        '这台手机还没上报书架。让老人打开一次新版 App（1.1.41+），或直接用上面的时间线恢复。',
        duration: const Duration(seconds: 6),
      );
      return;
    }

    final picked = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('推送哪一本？', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
        content: SizedBox(
          width: double.maxFinite,
          height: 420,
          child: ListView.separated(
            itemCount: shelf.length,
            separatorBuilder: (_, __) => const Divider(height: 1),
            itemBuilder: (_, i) {
              final b = shelf[i];
              return ListTile(
                title: Text(
                  '《${b['title'] ?? ''}》',
                  style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
                ),
                subtitle: Text(
                  '${b['author'] ?? ''}'
                  '${DeviceStats.intOf(b, 'count') > 0 ? ' · ${DeviceStats.intOf(b, 'count')} 回' : ''}',
                  style: const TextStyle(fontSize: 14),
                ),
                onTap: () => Navigator.pop(ctx, b),
              );
            },
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
        ],
      ),
    );
    if (picked == null || !mounted) return;

    final plan = await _askWhereToStart(picked);
    if (plan == null || !mounted) return;
    await _send(
      {
        'bookId': '${picked['id'] ?? ''}',
        'source': '${picked['source'] ?? ''}',
        'title': '${picked['title'] ?? ''}',
        'chapterIndex': plan.$1,
        'positionMs': plan.$2,
      },
    );
  }

  /// 从第几回、第几秒开始。默认从头（回目留空 = 第 1 回）。
  Future<(int, int)?> _askWhereToStart(Map<String, dynamic> book) async {
    final total = DeviceStats.intOf(book, 'count');
    final chapterCtrl = TextEditingController(text: '1');
    final minuteCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          '《${book['title'] ?? ''}》',
          style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              total > 0 ? '这本书共 $total 回' : '回目数未知',
              style: const TextStyle(fontSize: 16, height: 1.5, color: TingColors.muted),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: chapterCtrl,
              keyboardType: TextInputType.number,
              style: const TextStyle(fontSize: 20),
              decoration: const InputDecoration(
                labelText: '从第几回开始',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: minuteCtrl,
              keyboardType: TextInputType.number,
              style: const TextStyle(fontSize: 20),
              decoration: const InputDecoration(
                labelText: '从第几分钟开始（可留空）',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('推送', style: TextStyle(fontWeight: FontWeight.w700)),
          ),
        ],
      ),
    );
    final chapter = int.tryParse(chapterCtrl.text.trim()) ?? 1;
    final minute = int.tryParse(minuteCtrl.text.trim()) ?? 0;
    chapterCtrl.dispose();
    minuteCtrl.dispose();
    if (ok != true) return null;
    final idx = (chapter - 1).clamp(0, total > 0 ? total - 1 : 9999);
    return (idx, (minute * 60 * 1000).clamp(0, 24 * 3600 * 1000));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            TingBar(
              title: _selected == null ? '远程恢复' : (_selected!.deviceName.isEmpty
                  ? '远程恢复'
                  : _selected!.deviceName),
              actions: [
                if (_selected != null)
                  TextButton(
                    onPressed: () => setState(() {
                      _selected = null;
                      _history = const [];
                      _state = null;
                      _command = null;
                    }),
                    child: const Text('换设备', style: TextStyle(fontSize: 18)),
                  ),
              ],
            ),
            Expanded(child: _selected == null ? _deviceList() : _deviceDetail()),
          ],
        ),
      ),
    );
  }

  Widget _deviceList() {
    if (_loading) return const Center(child: CircularProgressIndicator(strokeWidth: 3));
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.cloud_off_rounded, size: 56, color: TingColors.muted),
              const SizedBox(height: 14),
              Text(_error!, textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 17, height: 1.5)),
              const SizedBox(height: 18),
              OutlinedButton(onPressed: _loadDevices, child: const Text('重试')),
            ],
          ),
        ),
      );
    }
    if (_devices.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text('还没有设备上报过。\n老人的手机联网后打开一次 App 就会出现。',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 18, height: 1.6, color: TingColors.muted)),
        ),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(T.pagePad, 0, T.pagePad, 16),
      itemCount: _devices.length,
      separatorBuilder: (_, __) => const SizedBox(height: 12),
      itemBuilder: (_, i) {
        final d = _devices[i];
        final stats = d.stats;
        final ver = [d.versionName, if (d.versionCode > 0) '(${d.versionCode})'].join();
        final cacheBytes = _intOf(stats?['cacheBytes']);
        return InkWell(
          borderRadius: BorderRadius.circular(T.radius),
          onTap: () {
            setState(() => _selected = d);
            _loadHistory();
          },
          child: Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: TingColors.surface,
              borderRadius: BorderRadius.circular(T.radius),
              border: Border.all(color: TingColors.line),
            ),
            child: Row(
              children: [
                const Icon(Icons.smartphone_rounded, size: 38, color: TingColors.primary),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        d.deviceName.isEmpty ? d.model : d.deviceName,
                        style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '${d.model.isEmpty ? '未知机型' : d.model}'
                        '${ver.isEmpty ? '' : ' · $ver'}'
                        '${cacheBytes > 0 ? ' · 缓存 ${fmtBytes(cacheBytes)}' : ''}',
                        style: const TextStyle(fontSize: 15, color: TingColors.muted),
                      ),
                    ],
                  ),
                ),
                const Icon(Icons.chevron_right_rounded, size: 30, color: TingColors.muted),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _deviceDetail() {
    final st = _state;
    final cmd = _command;
    final applied = _asMap(cmd?['applied']);

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(T.pagePad, 0, T.pagePad, 8),
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: TingColors.primarySoft,
              borderRadius: BorderRadius.circular(T.radius),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('现在在听',
                    style: TextStyle(fontSize: 15, color: TingColors.primary)),
                const SizedBox(height: 6),
                Text(
                  st == null
                      ? '还没有心跳（手机没打开 App？）'
                      : '《${st['title'] ?? ''}》\n第 ${_intOf(st['chapterIndex']) + 1} 回　'
                          '${_hms(_intOf(st['positionMs']))}'
                          '${st['playing'] == true ? '　正在放' : '　已暂停'}',
                  style: const TextStyle(fontSize: 20, height: 1.45, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: FilledButton(
                        onPressed: () => _send(
                          st ??
                              {
                                'bookId': '',
                                'source': '',
                                'title': '',
                                'chapterIndex': 0,
                                'positionMs': 0,
                              },
                          action: 'pause',
                        ),
                        style: FilledButton.styleFrom(
                          backgroundColor: TingColors.warn,
                          padding: const EdgeInsets.symmetric(vertical: 12),
                        ),
                        child: const Text('远程暂停', style: TextStyle(fontSize: 17)),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: OutlinedButton(
                        onPressed: _pickBookToPush,
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 12),
                        ),
                        child: const Text('推送一本', style: TextStyle(fontSize: 17)),
                      ),
                    ),
                  ],
                ),
                if (cmd != null && applied != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    '上次指令：${applied['ok'] == true ? '已生效' : '未生效'}'
                    '${applied['message'] == null ? '' : ' · ${applied['message']}'}',
                    style: const TextStyle(fontSize: 14, color: TingColors.muted),
                  ),
                ],
              ],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(T.pagePad, 6, T.pagePad, 6),
          child: Row(
            children: [
              const Text('最近听过',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
              const Spacer(),
              if (_loadingHistory)
                const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              else
                Text('${_history.length} 条',
                    style: const TextStyle(fontSize: 15, color: TingColors.muted)),
            ],
          ),
        ),
        Expanded(
          child: _history.isEmpty
              ? const Center(
                  child: Text('还没有位置记录',
                      style: TextStyle(fontSize: 17, color: TingColors.muted)),
                )
              : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(T.pagePad, 0, T.pagePad, 16),
                  itemCount: _history.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 8),
                  itemBuilder: (_, i) {
                    final row = _history[i];
                    final s = _asMap(row['state']) ?? const {};
                    final at = DateTime.fromMillisecondsSinceEpoch(_intOf(row['at']));
                    final isNow = i == 0;
                    return Container(
                      padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
                      decoration: BoxDecoration(
                        color: TingColors.surface,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: isNow ? TingColors.primary : TingColors.line,
                        ),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '${at.hour.toString().padLeft(2, '0')}:'
                                  '${at.minute.toString().padLeft(2, '0')}:'
                                  '${at.second.toString().padLeft(2, '0')}'
                                  '　《${s['title'] ?? ''}》',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                      fontSize: 16, fontWeight: FontWeight.w600),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  '第 ${_intOf(s['chapterIndex']) + 1} 回　'
                                  '${_hms(_intOf(s['positionMs']))}'
                                  '${s['playing'] == true ? ' · 播放中' : ''}',
                                  style: const TextStyle(fontSize: 14, color: TingColors.muted),
                                ),
                              ],
                            ),
                          ),
                          TextButton(
                            onPressed: isNow ? null : () => _send(s.cast<String, dynamic>()),
                            child: Text(isNow ? '当前' : '恢复到这儿',
                                style: const TextStyle(fontSize: 15)),
                          ),
                        ],
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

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

  static String _hms(int ms) {
    final d = Duration(milliseconds: ms < 0 ? 0 : ms);
    final h = d.inHours;
    final m = d.inMinutes % 60;
    final s = d.inSeconds % 60;
    final mm = m.toString().padLeft(2, '0');
    final ss = s.toString().padLeft(2, '0');
    return h > 0 ? '$h:$mm:$ss' : '$m:$ss';
  }
}
