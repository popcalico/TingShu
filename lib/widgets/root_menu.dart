import 'package:flutter/material.dart';

import '../core/theme/ting_theme.dart';
import '../pages/settings_page.dart';
import '../pages/shelf_page.dart';

/// 主界面右上角的菜单：只留两个去处——书架、设置。
///
/// 原来这里是"添加评书 / 全部书架 / 播放历史 / 推荐一本 / 设置"五项，
/// 家属自己都要找一下，老人更记不住。现在：
/// - 添加、推荐、历史都收进「书架」页里（它们本质都是"挑书"）
/// - 主界面只剩「书架」和「设置」两条路
class RootMenu extends StatelessWidget {
  const RootMenu({super.key, this.compact = false});

  /// true 时按钮更小（放在标题栏里用）
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<int>(
      tooltip: '菜单',
      iconSize: compact ? 26 : 28,
      padding: EdgeInsets.zero,
      splashRadius: 24,
      icon: const Icon(Icons.menu_rounded, color: TingColors.muted),
      offset: const Offset(0, 44),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      itemBuilder: (ctx) => [
        _item(1, Icons.menu_book_rounded, '书架'),
        _item(2, Icons.settings_outlined, '设置'),
      ],
      onSelected: (v) {
        if (v == 1) {
          Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ShelfPage()));
        } else if (v == 2) {
          Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SettingsPage()));
        }
      },
    );
  }

  PopupMenuItem<int> _item(int value, IconData icon, String label) {
    return PopupMenuItem<int>(
      value: value,
      height: 60,
      child: Row(
        children: [
          Icon(icon, size: 24, color: TingColors.primary),
          const SizedBox(width: 14),
          Text(
            label,
            style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
  }
}
