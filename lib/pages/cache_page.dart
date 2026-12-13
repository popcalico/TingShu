import 'package:flutter/material.dart';

import '../core/theme/ting_theme.dart';
import '../services/cache/cache_engine.dart';
import '../widgets/common.dart';

/// 缓存设置：占多少、上限多大、一键清空。
///
/// 上限原来写死 10G（`CacheEngine.maxBytes` 常量），1.2.2 起可以自己调。
class CachePage extends StatefulWidget {
  const CachePage({super.key});

  @override
  State<CachePage> createState() => _CachePageState();
}

class _CachePageState extends State<CachePage> {
  @override
  void initState() {
    super.initState();
    CacheEngine.instance.addListener(_onChanged);
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    CacheEngine.instance.removeListener(_onChanged);
    super.dispose();
  }

  Future<void> _pickLimit() async {
    final cache = CacheEngine.instance;
    final cur = cache.limitGb;
    const options = [5, 10, 20, 30, 50];
    final picked = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('最多存多少', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final g in options)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text('$g G', style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
                trailing: cur == g
                    ? const Icon(Icons.check_circle_rounded, color: TingColors.primary, size: 24)
                    : null,
                onTap: () => Navigator.pop(ctx, g),
              ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
        ],
      ),
    );
    if (picked == null || picked == cur) return;
    await cache.setLimitGb(picked);
    if (!mounted) return;
    showTip(context, '上限改成 $picked G，超出的会先删最早听过的');
  }

  Future<void> _clear() async {
    final cache = CacheEngine.instance;
    if (cache.usedBytes <= 0) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清空已存的声音？', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
        content: Text(
          '删掉 ${fmtBytes(cache.usedBytes)}，书和听到哪儿不会丢。',
          style: const TextStyle(fontSize: 17, height: 1.5),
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
    if (ok != true) return;
    await cache.clearAll();
    if (!mounted) return;
    showTip(context, '已清空');
  }

  @override
  Widget build(BuildContext context) {
    final cache = CacheEngine.instance;
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            const TingBar(title: '缓存'),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(T.pagePad, 0, T.pagePad, 24),
                children: [
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(18),
                    decoration: BoxDecoration(
                      color: TingColors.surface,
                      borderRadius: BorderRadius.circular(T.radius),
                      border: Border.all(color: TingColors.line),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${fmtBytes(cache.usedBytes)} / ${cache.limitGb} G',
                          style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(height: 10),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(6),
                          child: LinearProgressIndicator(
                            value: cache.usedRatio,
                            minHeight: 12,
                            backgroundColor: TingColors.line,
                            color: TingColors.primary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 22),
                  BigRow(
                    title: '最多存多少',
                    icon: Icons.tune_rounded,
                    value: '${cache.limitGb} G',
                    onTap: _pickLimit,
                  ),
                  const SizedBox(height: 8),
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 4),
                    child: Text(
                      '满了自动删最早听过的，最近听的留着。',
                      style: TextStyle(fontSize: 15, height: 1.5, color: TingColors.muted),
                    ),
                  ),
                  const SizedBox(height: 22),
                  BigRow(
                    title: '清空已存的声音',
                    icon: Icons.delete_outline_rounded,
                    value: cache.usedBytes <= 0 ? '没有可清的' : fmtBytes(cache.usedBytes),
                    valueColor: cache.usedBytes <= 0 ? TingColors.muted : TingColors.warn,
                    onTap: _clear,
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
