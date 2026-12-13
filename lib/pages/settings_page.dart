import 'package:flutter/material.dart';

import '../core/theme/ting_theme.dart';
import '../services/cache/cache_engine.dart';
import '../services/library.dart';
import '../services/recommend_catalog.dart';
import '../services/network_guard.dart';
import '../services/update_service.dart';
import '../widgets/common.dart';
import '../widgets/update_prompt.dart';
import '../services/family.dart';
import 'advanced_page.dart';
import 'family_page.dart';
import 'log_page.dart';
import 'catalog_page.dart';
import 'network_settings_page.dart';
import 'remote_page.dart';

/// 设置（家属用）：只在需要配置时进来一次，老人平时不会看到这一页。
///
/// 1.1.38 起只留四行，都是"能一眼看懂是什么"的：
/// 1. 远程评书链接（夸克网盘 + NAS 合成一页）
/// 2. 网络设置（只用 WiFi + 网络检测合成一页）
/// 3. 远程恢复（家属在外面把老人拉回原位）
/// 4. 高级（存储、备份、更新、权限、调试全收在下一层）
///
/// 原来十几行平铺，家属打开先被劝退；现在想改什么，一层就能找到。
class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  @override
  void initState() {
    super.initState();
    // QuarkApi / NasSource 不是 ChangeNotifier，靠"从子页返回时 setState"刷新
    Library.instance.addListener(_onChanged);
    NetworkGuard.instance.addListener(_onChanged);
    _refreshCatalog();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    Library.instance.removeListener(_onChanged);
    NetworkGuard.instance.removeListener(_onChanged);
    super.dispose();
  }

  /// 推荐名录：本地有几条、有没有改了没同步
  int _catalogCount = 0;
  bool _catalogDirty = false;

  Future<void> _refreshCatalog() async {
    final cat = RecommendCatalog.instance;
    await cat.load();
    if (!mounted) return;
    setState(() {
      _catalogCount = cat.count;
      _catalogDirty = cat.dirty;
    });
  }

  String get _catalogText {
    if (_catalogCount == 0) return '还没有名录';
    return _catalogDirty ? '$_catalogCount 条 · 未同步' : '$_catalogCount 条';
  }

  @override
  Widget build(BuildContext context) {
    final lib = Library.instance;
    final g = NetworkGuard.instance;

    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            const TingBar(title: '设置'),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(T.pagePad, 0, T.pagePad, 24),
                children: [
                  _section('设备与家庭'),
                  BigRow(
                    title: '家庭',
                    icon: Icons.family_restroom_rounded,
                    value: Family.instance.isSuper
                        ? '最高管理权限'
                        : (Family.instance.hasFamily
                            ? (Family.instance.familyName.isEmpty ? '已加入' : Family.instance.familyName)
                            : '未加入'),
                    valueColor: Family.instance.canManage ? TingColors.done : TingColors.warn,
                    onTap: () async {
                      await Navigator.of(context).push(
                        MaterialPageRoute(builder: (_) => const FamilyPage()),
                      );
                      if (mounted) setState(() {});
                    },
                  ),
                  const Padding(
                    padding: EdgeInsets.only(top: 8, left: 4),
                    child: Text(
                      '远程恢复、推送、看日志都需要家庭；只有同一个家庭的设备能相互管理',
                      style: TextStyle(fontSize: 15, height: 1.5, color: TingColors.muted),
                    ),
                  ),
                  const SizedBox(height: 22),

                  _section('本机'),
                  BigRow(
                    title: '缓存占用',
                    icon: Icons.sd_storage_rounded,
                    value: '${fmtBytes(CacheEngine.instance.usedBytes)} / 10 G',
                    onTap: _confirmClearCache,
                  ),
                  const Padding(
                    padding: EdgeInsets.only(top: 8, left: 4),
                    child: Text(
                      '边听边存，最多 10G。存满自动删最早听过的，最近听过的会留着。点一下可清空。',
                      style: TextStyle(fontSize: 15, height: 1.5, color: TingColors.muted),
                    ),
                  ),
                  const SizedBox(height: 10),
                  BigRow(
                    title: '当前版本',
                    icon: Icons.info_outline_rounded,
                    value: UpdateService.instance.versionLabel,
                    onTap: _checkUpdate,
                  ),
                  const SizedBox(height: 10),
                  BigRow(
                    title: '设备日志',
                    icon: Icons.receipt_long_rounded,
                    value: '看老人做了什么',
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => const LogPage()),
                    ),
                  ),
                  const SizedBox(height: 22),

                  _section('推荐'),
                  BigRow(
                    title: '推荐名录',
                    icon: Icons.list_alt_rounded,
                    value: _catalogText,
                    valueColor: _catalogDirty
                        ? TingColors.warn
                        : (_catalogCount > 0 ? TingColors.done : TingColors.warn),
                    onTap: () async {
                      await Navigator.of(context).push(
                        MaterialPageRoute(builder: (_) => const CatalogPage()),
                      );
                      await _refreshCatalog();
                    },
                  ),
                  const Padding(
                    padding: EdgeInsets.only(top: 8, left: 4),
                    child: Text(
                      '「推荐一本」给老人挑书的顺序，就按这份名录走。'
                      '可以在这台手机上改、排序，再同步给所有手机。',
                      style: TextStyle(fontSize: 15, height: 1.5, color: TingColors.muted),
                    ),
                  ),
                  const SizedBox(height: 22),

                  _section('网络'),
                  BigRow(
                    title: '网络设置',
                    icon: Icons.wifi_rounded,
                    value: lib.wifiOnly ? '只用 WiFi' : '随时联网',
                    valueColor: lib.wifiOnly ? TingColors.done : TingColors.warn,
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => const NetworkSettingsPage()),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(top: 8, left: 4),
                    child: Text(
                      '当前网络：${g.label}${g.metered ? '（计费）' : ''}',
                      style: const TextStyle(fontSize: 15, color: TingColors.muted),
                    ),
                  ),
                  const SizedBox(height: 22),

                  _section('远程（家属用）'),
                  BigRow(
                    title: '远程恢复',
                    icon: Icons.settings_remote_rounded,
                    value: '拉回原位',
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => const RemotePage()),
                    ),
                  ),
                  const SizedBox(height: 6),
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 4),
                    child: Text(
                      '老人误触跳走之后，在这里挑一个"误触之前"的时间点，'
                      '他手机上大约 10 秒内回到那儿。',
                      style: TextStyle(fontSize: 15, height: 1.55, color: TingColors.muted),
                    ),
                  ),
                  const SizedBox(height: 22),

                  BigRow(
                    title: '高级',
                    icon: Icons.tune_rounded,
                    value: '进去看',
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => const AdvancedPage()),
                    ),
                  ),
                  const Padding(
                    padding: EdgeInsets.only(top: 8, left: 4),
                    child: Text(
                      '手机存储、书架备份、版本更新、锁屏保护、调试工具',
                      style: TextStyle(fontSize: 15, color: TingColors.muted),
                    ),
                  ),
                  const SizedBox(height: 30),

                  Center(
                    child: Text(
                      '听评书  ${UpdateService.instance.versionLabel}\n只为听评书做的',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 15,
                        height: 1.6,
                        color: TingColors.muted,
                      ),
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


  // ---------- 缓存与更新（1.2.1 起从「高级」移到这一页） ----------

  Future<void> _confirmClearCache() async {
    final cache = CacheEngine.instance;
    if (cache.usedBytes <= 0) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清空已存的声音？', style: TextStyle(fontSize: 24, fontWeight: FontWeight.w700)),
        content: Text(
          '会删掉 ${fmtBytes(cache.usedBytes)} 已下载的声音，书和听到哪儿不会丢。',
          style: const TextStyle(fontSize: T.fontBody, height: 1.5),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('不了')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('清空', style: TextStyle(color: TingColors.warn)),
          ),
        ],
      ),
    );
    if (ok == true) {
      await cache.clearAll();
      if (mounted) setState(() {});
    }
  }

  Future<void> _checkUpdate() async {
    final svc = UpdateService.instance;
    if (!svc.configured) {
      showTip(context, '这台手机没配置更新地址，检查不了更新');
      return;
    }
    if (!mounted) return;
    if (NetworkGuard.instance.blocked) {
      showTip(context, '现在是移动数据，已按设置不检查更新。连上 WiFi 再试。');
      return;
    }
    final messenger = ScaffoldMessenger.of(context);
    messenger.showSnackBar(const SnackBar(content: Text('正在检查更新…')));
    try {
      final info = await svc.fetchLatest();
      if (!mounted) return;
      if (info == null) {
        messenger.showSnackBar(const SnackBar(content: Text('服务器返回的内容看不懂')));
        return;
      }
      if (info.versionCode <= svc.currentCode) {
        messenger.showSnackBar(SnackBar(content: Text('已经是最新版本 ${svc.currentName}')));
        return;
      }
      await UpdatePrompt.show(context, info);
    } catch (e) {
      if (!mounted) return;
      messenger.showSnackBar(SnackBar(content: Text('检查失败：${'$e'.replaceFirst('Exception: ', '')}')));
    }
  }

  Widget _section(String text) => Padding(
        padding: const EdgeInsets.only(bottom: 10, left: 4),
        child: Text(
          text,
          style: const TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.w700,
            color: TingColors.muted,
            letterSpacing: 1,
          ),
        ),
      );
}
