import 'dart:async';

import 'package:flutter/material.dart';

import '../core/theme/ting_theme.dart';
import '../services/backup_service.dart';
import '../services/library.dart';
import '../services/notify_permission.dart';
import '../services/update_service.dart';
import 'common.dart';
import 'update_prompt.dart';

/// 主界面（播放页）需要、但跟"播放"没关系的几件杂事：
/// 查更新、备份恢复提示、通知权限提示条。
///
/// 1.1.38 起首页就是播放页，这几件事从原来的 HomePage 搬到这里，
/// 逻辑一行没改——它们不该为了首页改版而消失。

/// 启动时静默查一次更新。没联网、没配地址、服务器挂了都直接跳过。
Future<void> autoCheckUpdateOnStart(BuildContext context) async {
  final svc = UpdateService.instance;
  final info = await svc.autoCheckOnStart();
  if (info == null || !context.mounted) return;
  await UpdatePrompt.show(context, info);
}

bool _offeredRestore = false;

/// 书架是空的、但公共目录里有备份 → 问一句要不要恢复。
///
/// 这是给"更新完发现书架空了"准备的兜底：数据读坏了/被覆盖了，
/// 至少还能从备份里把书和进度捞回来。
Future<void> maybeOfferRestore(BuildContext context) async {
  if (_offeredRestore) return;
  if (Library.instance.shelf.isNotEmpty) return;
  if (Library.instance.restoreDeclined) return;
  final b = await BackupService.instance.peek();
  if (b == null || b.books == 0) return;
  _offeredRestore = true;
  if (!context.mounted) return;

  final go = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text(
        '书架是空的，要恢复吗？',
        style: TextStyle(fontSize: 24, fontWeight: FontWeight.w700),
      ),
      content: Text(
        '找到一份备份，里面有 ${b.books} 部书，还有听到哪儿了。\n\n'
        '要恢复到书架上吗？',
        style: const TextStyle(fontSize: 18, height: 1.6),
      ),
      actions: [
        TextButton(
          onPressed: () {
            Library.instance.declineRestore();
            Navigator.pop(ctx, false);
          },
          child: const Text('不用了'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: const Text(
            '恢复',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
          ),
        ),
      ],
    ),
  );
  if (go != true || !context.mounted) return;
  final ok = await BackupService.instance.restoreNow();
  if (!context.mounted) return;
  showTip(context, ok ? '已恢复 ${b.books} 部书' : '恢复失败，备份可能损坏');
}

/// 通知权限没开时，主界面顶部挂一条提示。
///
/// 锁屏控件是老人最常用的入口，没权限就等于"按了没反应"，
/// 必须在主界面能看见一行字告诉他去哪儿开。
class NotifyBanner extends StatelessWidget {
  const NotifyBanner({super.key, required this.onOpen});

  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(T.pagePad, 0, T.pagePad, 10),
      child: Material(
        color: TingColors.warn.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: onOpen,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            child: Row(
              children: [
                const Icon(Icons.notifications_off_rounded, size: 28, color: TingColors.warn),
                const SizedBox(width: 12),
                const Expanded(
                  child: Text(
                    '通知没打开，锁屏后不能暂停',
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, height: 1.35),
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  '去打开',
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                    color: TingColors.primary,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 通知权限查询 / 申请：拒过一次后系统不再弹框，只能带去设置页手动开
Future<bool> checkNotify() async {
  try {
    return await NotifyPermission.has();
  } catch (_) {
    return true;
  }
}

Future<bool> askNotify() async {
  try {
    await NotifyPermission.request();
    var ok = await NotifyPermission.has();
    if (!ok) await NotifyPermission.openSettings();
    ok = await NotifyPermission.has();
    return ok;
  } catch (_) {
    return true;
  }
}
