import 'package:flutter/material.dart';

import '../core/theme/ting_theme.dart';
import '../services/recommend_catalog.dart';
import '../widgets/common.dart';

/// 推荐名录管理：看、改、排序、同步到服务器。
///
/// 为什么放在手机上：家属不一定会用服务器、也不一定带着电脑。
/// 老人说"想听《杨家将》"，家属在手机上点两下就能加进去，比发消息给开发者快得多。
class CatalogPage extends StatefulWidget {
  const CatalogPage({super.key});

  @override
  State<CatalogPage> createState() => _CatalogPageState();
}

class _CatalogPageState extends State<CatalogPage> {
  RecommendCatalog get _cat => RecommendCatalog.instance;

  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    await _cat.load();
    if (!mounted) return;
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final items = _cat.items;
    final at = _cat.updatedAt;

    return Scaffold(
      backgroundColor: TingColors.bg,
      body: SafeArea(
        child: Column(
          children: [
            TingBar(
              title: '推荐名录',
              subtitle: _cat.dirty
                  ? '${items.length} 条 · 有修改未同步'
                  : (at == null
                      ? '${items.length} 条'
                      : '${items.length} 条 · ${at.month}月${at.day}日同步'),
              actions: [
                IconButton(
                  tooltip: '从服务器更新',
                  iconSize: 30,
                  onPressed: _busy ? null : _pull,
                  icon: const Icon(Icons.cloud_download_outlined, color: TingColors.ink),
                ),
              ],
            ),
            Expanded(
              child: items.isEmpty
                  ? _empty()
                  : ListView.separated(
                      padding: const EdgeInsets.fromLTRB(T.pagePad, 4, T.pagePad, 16),
                      itemCount: items.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 10),
                      itemBuilder: (context, i) => _tile(i, items[i]),
                    ),
            ),
            _bottomBar(items.length),
          ],
        ),
      ),
    );
  }

  Widget _empty() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.list_alt_rounded, size: 64, color: TingColors.line),
            const SizedBox(height: 14),
            const Text(
              '名录还是空的',
              style: TextStyle(fontSize: T.fontTitle, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 8),
            const Text(
              '点下面的「添加一本」，或者点右上角先从服务器拉一份',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 17, height: 1.6, color: TingColors.muted),
            ),
            const SizedBox(height: 16),
            TextButton(onPressed: _pull, child: const Text('从服务器更新')),
          ],
        ),
      ),
    );
  }

  Widget _tile(int i, RecommendItem it) {
    return InkWell(
      borderRadius: BorderRadius.circular(T.radius),
      onTap: () => _actions(i),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: TingColors.surface,
          borderRadius: BorderRadius.circular(T.radius),
          border: Border.all(color: TingColors.line),
        ),
        child: Row(
          children: [
            Container(
              width: 38,
              height: 38,
              alignment: Alignment.center,
              decoration: const BoxDecoration(
                color: TingColors.primarySoft,
                shape: BoxShape.circle,
              ),
              child: Text(
                '${i + 1}',
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                  color: TingColors.primary,
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    it.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w600,
                      color: TingColors.ink,
                    ),
                  ),
                  if (it.author.isNotEmpty || it.note.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        [it.author, it.note].where((s) => s.isNotEmpty).join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 15, color: TingColors.muted),
                      ),
                    ),
                  if (it.keyword.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        '搜：${it.keyword}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 13, color: TingColors.muted),
                      ),
                    ),
                ],
              ),
            ),
            const Icon(Icons.more_horiz_rounded, size: 28, color: TingColors.muted),
          ],
        ),
      ),
    );
  }

  Widget _bottomBar(int count) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(T.pagePad, 8, T.pagePad, 12),
      child: Row(
        children: [
          Expanded(
            child: OutlinedButton.icon(
              onPressed: _busy ? null : () => _edit(null),
              icon: const Icon(Icons.add_rounded, size: 26),
              label: const Text('添加一本'),
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(0, T.buttonHeightSmall),
                textStyle: const TextStyle(fontSize: 19, fontWeight: FontWeight.w600),
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: FilledButton.icon(
              onPressed: _busy || count == 0 ? null : _push,
              icon: _busy
                  ? const SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(strokeWidth: 3, color: Colors.white),
                    )
                  : const Icon(Icons.cloud_upload_outlined, size: 26),
              label: const Text('同步'),
              style: FilledButton.styleFrom(
                minimumSize: const Size(0, T.buttonHeightSmall),
                textStyle: const TextStyle(fontSize: 19, fontWeight: FontWeight.w700),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ---------------- 操作 ----------------

  Future<void> _actions(int i) async {
    final it = _cat.items[i];
    final act = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: TingColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 20, 6),
              child: Text(
                it.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: T.fontTitle, fontWeight: FontWeight.w700),
              ),
            ),
            _sheetItem(ctx, 'edit', Icons.edit_outlined, '修改'),
            if (i > 0) _sheetItem(ctx, 'up', Icons.arrow_upward_rounded, '往前放（更优先）'),
            if (i < _cat.items.length - 1)
              _sheetItem(ctx, 'down', Icons.arrow_downward_rounded, '往后放'),
            _sheetItem(ctx, 'del', Icons.delete_outline_rounded, '删除', danger: true),
            const SizedBox(height: 10),
          ],
        ),
      ),
    );
    if (act == null || !mounted) return;
    switch (act) {
      case 'edit':
        await _edit(i);
      case 'up':
        await _cat.move(i, i - 1);
        await _reload();
      case 'down':
        await _cat.move(i, i + 1);
        await _reload();
      case 'del':
        await _delete(i);
    }
  }

  Widget _sheetItem(BuildContext ctx, String value, IconData icon, String label,
      {bool danger = false}) {
    final color = danger ? TingColors.warn : TingColors.ink;
    return ListTile(
      onTap: () => Navigator.pop(ctx, value),
      leading: Icon(icon, size: 28, color: color),
      title: Text(
        label,
        style: TextStyle(fontSize: 19, fontWeight: FontWeight.w600, color: color),
      ),
      minVerticalPadding: 14,
    );
  }

  Future<void> _delete(int i) async {
    final it = _cat.items[i];
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('从名录里删掉？', style: TextStyle(fontSize: 24, fontWeight: FontWeight.w700)),
        content: Text(
          '《${it.title}》将从推荐名录里移除。\n'
          '之后点「同步到服务器」才会影响其他手机。',
          style: const TextStyle(fontSize: 18, height: 1.6),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('删除', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await _cat.removeAt(i);
    await _reload();
  }

  /// [index] 为 null 表示新增
  Future<void> _edit(int? index) async {
    final old = index == null ? null : _cat.items[index];
    final title = TextEditingController(text: old?.title ?? '');
    final author = TextEditingController(text: old?.author ?? '');
    final keyword = TextEditingController(text: old?.keyword ?? '');
    final note = TextEditingController(text: old?.note ?? '');

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          index == null ? '添加一本' : '修改',
          style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w700),
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _field(title, '书名（必填）', hint: '白眉大侠'),
              _field(author, '演员', hint: '单田芳'),
              _field(keyword, '搜索词（可不填）', hint: '评书 单田芳 白眉大侠'),
              _field(note, '备注（可不填）', hint: '经典武侠，320 回'),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('保存', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
          ),
        ],
      ),
    );
    if (saved != true) return;
    if (title.text.trim().isEmpty) {
      if (!mounted) return;
      showTip(context, '书名不能为空');
      return;
    }

    final item = RecommendItem(
      title: title.text.trim(),
      author: author.text.trim(),
      keyword: keyword.text.trim(),
      note: note.text.trim(),
    );
    if (index == null) {
      await _cat.add(item);
    } else {
      await _cat.updateAt(index, item);
    }
    await _reload();
  }

  Widget _field(TextEditingController c, String label, {String? hint}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: TextField(
        controller: c,
        style: const TextStyle(fontSize: 18),
        decoration: InputDecoration(
          labelText: label,
          hintText: hint,
          labelStyle: const TextStyle(fontSize: 17),
          border: const OutlineInputBorder(),
          isDense: true,
        ),
      ),
    );
  }

  Future<void> _pull() async {
    if (_cat.dirty) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('会覆盖手机上的修改', style: TextStyle(fontSize: 24, fontWeight: FontWeight.w700)),
          content: const Text(
            '手机上的名录有改动还没同步。\n现在从服务器更新，这些改动会丢失。',
            style: TextStyle(fontSize: 18, height: 1.6),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('仍然更新', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
            ),
          ],
        ),
      );
      if (ok != true) return;
    }
    setState(() => _busy = true);
    final ok = await _cat.refresh();
    if (!mounted) return;
    setState(() => _busy = false);
    showTip(context, ok ? '已从服务器更新：${_cat.count} 条' : '更新失败，先用着手上这份');
  }

  Future<void> _push() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('同步到服务器？', style: TextStyle(fontSize: 24, fontWeight: FontWeight.w700)),
        content: Text(
          '会用手机上的 ${_cat.count} 条名录覆盖服务器上的那份。\n'
          '其他手机下次拉取时也会用这份。',
          style: const TextStyle(fontSize: 18, height: 1.6),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('同步', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
          ),
        ],
      ),
    );
    if (ok != true) return;
    setState(() => _busy = true);
    final done = await _cat.push();
    if (!mounted) return;
    setState(() => _busy = false);
    await _reload();
    if (!mounted) return;
    showTip(context, done ? '已同步 ${_cat.count} 条到服务器' : '同步失败：${_cat.lastError ?? "网络不通"}');
  }
}
