import 'dart:async';

import 'package:flutter/material.dart';

import '../core/theme/ting_theme.dart';
import '../services/library.dart';
import '../services/network_guard.dart';
import '../widgets/common.dart';

/// 网络设置：把"只用 WiFi 联网"和"网络检测"合成一页。
///
/// 原来是设置页里两行并排，中间还夹着说明文字，家属看不出它们是一回事：
/// 上面是"允不允许用流量"，下面是"现在到底算哪种网络"。
/// 合成一页之后，顺序就是"先定规则 → 再看现状"。
class NetworkSettingsPage extends StatefulWidget {
  const NetworkSettingsPage({super.key});

  @override
  State<NetworkSettingsPage> createState() => _NetworkSettingsPageState();
}

class _NetworkSettingsPageState extends State<NetworkSettingsPage> {
  @override
  void initState() {
    super.initState();
    NetworkGuard.instance.addListener(_onNetChanged);
    // 进来先问一次系统，别把启动时的旧值显示给人看
    unawaited(NetworkGuard.instance.ensureFresh(force: true).then((_) {
      if (mounted) setState(() {});
    }));
  }

  void _onNetChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    NetworkGuard.instance.removeListener(_onNetChanged);
    super.dispose();
  }

  Future<void> _toggleWifiOnly() async {
    final lib = Library.instance;
    final next = !lib.wifiOnly;
    await lib.setWifiOnly(next);
    if (!mounted) return;
    setState(() {});
    showTip(context, next ? '已开启：移动数据下不再联网下载' : '已关闭：移动数据也会联网，注意流量');
  }

  Future<void> _checkNetwork() async {
    final g = NetworkGuard.instance;
    await g.ensureFresh(force: true);
    if (!mounted) return;
    setState(() {});
    g.logDecision('手动检测');
    showTip(
      context,
      '现在：${g.label}${g.metered ? "（计费）" : ""}，'
      '按设置${g.blocked ? "不联网" : "可以联网"}',
    );
  }

  @override
  Widget build(BuildContext context) {
    final lib = Library.instance;
    final g = NetworkGuard.instance;
    final blocked = g.blocked;

    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            const TingBar(title: '网络设置'),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(T.pagePad, 0, T.pagePad, 24),
                children: [
                  BigRow(
                    title: '只用 WiFi 联网',
                    icon: Icons.wifi_rounded,
                    value: lib.wifiOnly ? '已开启' : '已关闭',
                    valueColor: lib.wifiOnly ? TingColors.done : TingColors.warn,
                    onTap: _toggleWifiOnly,
                  ),
                  const SizedBox(height: 8),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: Text(
                      lib.wifiOnly
                          ? '开启后：移动数据下不播放还没存到手机里的回目、不缓存、'
                              '不检查更新、不上报日志。已经存过的照常听。'
                          : '关闭后：移动数据也会联网播放、缓存和更新，请注意流量。',
                      style: const TextStyle(fontSize: 15, height: 1.55, color: TingColors.muted),
                    ),
                  ),
                  const SizedBox(height: 22),

                  BigRow(
                    title: '网络检测',
                    icon: Icons.network_check_rounded,
                    value: blocked ? '现在不联网' : '允许联网',
                    valueColor: blocked ? TingColors.warn : TingColors.done,
                    onTap: _checkNetwork,
                  ),
                  const SizedBox(height: 8),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: Text(
                      // 家属远程排查时，让老人念这一行就行
                      '当前网络：${g.label}'
                      '${g.metered ? '（计费）' : ''}\n'
                      '类型 ${g.kind.code} · 计费 ${g.metered ? "是" : "否"}'
                      ' · 开关 ${lib.wifiOnly ? "开" : "关"}'
                      '${g.effectiveKind != g.kind ? " · 判定用 ${g.effectiveKind.code}" : ""}',
                      style: const TextStyle(fontSize: 14, height: 1.6, color: TingColors.muted),
                    ),
                  ),
                  const SizedBox(height: 22),

                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: TingColors.primarySoft,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Text(
                      '为什么要有这个开关：老人不小心点开一集，几十兆流量就没了。'
                      '开着它，只有连 WiFi 时才会下载新内容；'
                      '已经存到手机里的，走流量也能照常听。',
                      style: TextStyle(fontSize: 15, height: 1.6, color: TingColors.primary),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
