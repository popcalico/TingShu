import 'dart:async';

import 'package:flutter/material.dart';

import '../core/theme/ting_theme.dart';
import '../player/ting_player.dart';
import '../services/app_log.dart';
import '../services/cache/cache_engine.dart';
import '../services/library.dart';
import '../services/network_guard.dart';
import '../services/recommend.dart';
import '../services/update_service.dart';
import '../widgets/common.dart';
import '../widgets/home_extras.dart';
import '../widgets/remote_push.dart';
import '../widgets/root_menu.dart';
import 'shelf_page.dart';

/// 播放页：只有"上一回 / 播放 / 下一回"和一根进度条。
///
/// 老人不需要"播放器"，他们需要"一个能出声的开关"。
/// 所以中间那个播放键做到 148dp，屏幕再小也一按就中。
class PlayerPage extends StatefulWidget {
  const PlayerPage({super.key, this.root = false});

  /// true = 这一页就是首页（1.1.38 起）。
  /// 区别只在外壳：不显示返回箭头，右上角换成"书架/设置"菜单；
  /// 没书可放时给一个「去书架挑一本」，而不是一句"还没有开始听"。
  final bool root;

  @override
  State<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends State<PlayerPage> {
  bool _notifyOk = true;

  @override
  void initState() {
    super.initState();
    if (widget.root) {
      // 首页要管的三件杂事：通知权限提示条、静默查更新、备份恢复提示
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _refreshNotify();
        // 首页就是播放页：把上次听的那回摆好（不出声），按一下才继续
        unawaited(TingPlayer.instance.prepareCurrent());
        unawaited(autoCheckUpdateOnStart(context));
        unawaited(maybeOfferRestore(context));
      });
    }
  }

  Future<void> _refreshNotify() async {
    final ok = await checkNotify();
    if (!mounted) return;
    setState(() => _notifyOk = ok);
  }

  Future<void> _openNotify() async {
    await askNotify();
    await _refreshNotify();
  }

  @override
  void dispose() {
    // 离开播放页立刻落一次进度。
    // 进度定时器是 5 秒一次，若用户听了几秒就退回首页，
    // 首页那张"继续收听"卡片拿到的还是 0，点进去就会从头开始。
    unawaited(TingPlayer.instance.saveNow());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = TingPlayer.instance;
    return Scaffold(
      body: SafeArea(
        child: AnimatedBuilder(
          animation: Listenable.merge([p, CacheEngine.instance]),
          builder: (context, _) {
            final book = p.book;
            final chapter = p.chapter;
            if (book == null) {
              return Column(
                children: [
                  TingBar(
                    title: '听评书',
                    showBack: !widget.root,
                    actions: widget.root ? const [RootMenu(compact: true)] : const [],
                  ),
                  Expanded(child: _emptyView()),
                ],
              );
            }
            return Column(
              children: [
                TingBar(
                  title: book.title,
                  subtitle: book.author,
                  showBack: !widget.root,
                  actions: widget.root
                      ? [
                          const RootMenu(compact: true),
                        ]
                      : const [],
                ),
                if (widget.root && !_notifyOk) NotifyBanner(onOpen: _openNotify),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: T.pagePad),
                    child: Column(
                      children: [
                        const Spacer(flex: 1),
                        _TitleBlock(
                          title: chapter?.numbered ?? '',
                          subtitle: book.title,
                        ),
                        const Spacer(flex: 2),
                        if (p.state == TingState.preparing)
                          _PreparingView(player: p)
                        else if (p.state == TingState.error)
                          _ErrorView(player: p)
                        else ...[
                          _ProgressBar(player: p),
                          const SizedBox(height: 26),
                          _PlayButton(player: p),
                        ],
                        const Spacer(flex: 2),
                        if (p.state == TingState.finished) _FinishedHint(),
                        _PrevNextRow(player: p),
                        const SizedBox(height: 6),
                        // 只在测试线出现：家属把自己试听觉得好的这本推到老人手机。
                        // 标准线不显示——老人误触到"推到别的手机"没有意义。
                        if (UpdateService.instance.channel == UpdateChannel.beta)
                          _RemotePushButton(player: p),
                        const SizedBox(height: 4),
                        _SkipBookButton(player: p),
                        const SizedBox(height: 8),
                        _BottomTools(player: p),
                        const SizedBox(height: 12),
                      ],
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  /// 没有任何书可放时的样子（只有 root 会看到）。
  ///
  /// 不再让老人对着"还没有开始听"发呆：给一个大按钮直接去书架，
  /// 书架里能添加、能推荐、能看历史——挑书的事都在那一页。
  Widget _emptyView() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.headphones_rounded, size: 72, color: TingColors.muted),
            const SizedBox(height: 18),
            const Text(
              '还没有在听的书',
              style: TextStyle(fontSize: 24, fontWeight: FontWeight.w700, color: TingColors.ink),
            ),
            const SizedBox(height: 8),
            const Text(
              '去书架挑一本，点一下就出声',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 17, height: 1.5, color: TingColors.muted),
            ),
            const SizedBox(height: 24),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const ShelfPage()),
                ),
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(T.buttonHeight),
                ),
                child: const Text(
                  '去书架挑一本',
                  style: TextStyle(fontSize: 24, fontWeight: FontWeight.w700),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TitleBlock extends StatelessWidget {
  final String title;
  final String subtitle;

  const _TitleBlock({required this.title, required this.subtitle});

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Text(
          title,
          textAlign: TextAlign.center,
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            fontSize: 28,
            height: 1.35,
            fontWeight: FontWeight.w700,
            color: TingColors.ink,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          subtitle,
          textAlign: TextAlign.center,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: T.fontSmall, color: TingColors.muted),
        ),
      ],
    );
  }
}

class _PreparingView extends StatelessWidget {
  final TingPlayer player;

  const _PreparingView({required this.player});

  @override
  Widget build(BuildContext context) {
    final pct = (player.loadProgress * 100).clamp(0, 100).toStringAsFixed(0);
    return Column(
      children: [
        SizedBox(
          width: 132,
          height: 132,
          child: Stack(
            alignment: Alignment.center,
            children: [
              SizedBox(
                width: 132,
                height: 132,
                child: CircularProgressIndicator(
                  value: player.loadProgress > 0 ? player.loadProgress : null,
                  strokeWidth: 10,
                  color: TingColors.primary,
                  backgroundColor: TingColors.line,
                ),
              ),
              Text(
                player.loadProgress > 0 ? '$pct%' : '',
                style: const TextStyle(
                  fontSize: 30,
                  fontWeight: FontWeight.w700,
                  color: TingColors.primary,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 20),
        const Text(
          '正在打开这一回…',
          style: TextStyle(fontSize: T.fontBody, fontWeight: FontWeight.w600, color: TingColors.ink),
        ),
        const SizedBox(height: 6),
        const Text(
          '边听边存，不用等整回下完',
          style: TextStyle(fontSize: 15, color: TingColors.muted),
        ),
      ],
    );
  }
}

class _ErrorView extends StatelessWidget {
  final TingPlayer player;

  const _ErrorView({required this.player});

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        const Icon(Icons.cloud_off_rounded, size: 72, color: TingColors.warn),
        const SizedBox(height: 16),
        Text(
          player.error ?? '这一回没放出来',
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: T.fontBody, height: 1.5, color: TingColors.ink),
        ),
        const SizedBox(height: 22),
        SizedBox(
          width: 240,
          child: FilledButton(
            onPressed: () => player.resumeOrOpenCurrent(),
            child: const Text('再试一次'),
          ),
        ),
      ],
    );
  }
}

class _ProgressBar extends StatefulWidget {
  final TingPlayer player;

  const _ProgressBar({required this.player});

  @override
  State<_ProgressBar> createState() => _ProgressBarState();
}

class _ProgressBarState extends State<_ProgressBar> {
  double? _dragging;

  @override
  Widget build(BuildContext context) {
    final p = widget.player;
    final max = p.duration.inMilliseconds.toDouble();
    final value = (_dragging ?? p.position.inMilliseconds.toDouble()).clamp(0.0, max <= 0 ? 1.0 : max);

    return Column(
      children: [
        SizedBox(
          height: 44,
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 14,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 15),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 34),
            ),
            child: Slider(
              value: value,
              max: max <= 0 ? 1 : max,
              onChanged: max <= 0
                  ? null
                  : (v) => setState(() => _dragging = v),
              onChangeEnd: max <= 0
                  ? null
                  : (v) async {
                      await p.seek(Duration(milliseconds: v.toInt()));
                      setState(() => _dragging = null);
                    },
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                fmtDuration(Duration(milliseconds: value.toInt())),
                style: const TextStyle(fontSize: T.fontBody, color: TingColors.muted),
              ),
              Text(
                fmtDuration(p.duration),
                style: const TextStyle(fontSize: T.fontBody, color: TingColors.muted),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _PlayButton extends StatelessWidget {
  final TingPlayer player;

  const _PlayButton({required this.player});

  @override
  Widget build(BuildContext context) {
    final playing = player.isPlaying;
    return GestureDetector(
      onTap: () => player.toggle(),
      child: Container(
        width: T.playButton,
        height: T.playButton,
        decoration: BoxDecoration(
          color: TingColors.primary,
          shape: BoxShape.circle,
        ),
        child: Icon(
          playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
          size: 84,
          color: Colors.white,
        ),
      ),
    );
  }
}

/// 「推到别的手机」：把正在播的这本（含回目）发给另一台设备。
class _RemotePushButton extends StatelessWidget {
  final TingPlayer player;

  const _RemotePushButton({required this.player});

  @override
  Widget build(BuildContext context) {
    final b = player.book;
    if (b == null) return const SizedBox.shrink();
    return TextButton.icon(
      onPressed: () => showRemotePush(
        context,
        book: b,
        chapterIndex: player.index,
        positionMs: player.position.inMilliseconds,
      ),
      icon: const Icon(Icons.send_rounded, size: 22, color: TingColors.muted),
      label: const Text(
        '推到别的手机',
        style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: TingColors.muted),
      ),
    );
  }
}

class _PrevNextRow extends StatelessWidget {
  final TingPlayer player;

  const _PrevNextRow({required this.player});

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: _SideButton(
            label: '上一回',
            icon: Icons.skip_previous_rounded,
            enabled: player.hasPrev,
            onTap: player.previous,
          ),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: _SideButton(
            label: '下一回',
            icon: Icons.skip_next_rounded,
            enabled: player.hasNext,
            onTap: player.next,
          ),
        ),
      ],
    );
  }
}

class _SideButton extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool enabled;
  final VoidCallback onTap;

  const _SideButton({
    required this.label,
    required this.icon,
    required this.enabled,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Opacity(
      opacity: enabled ? 1 : 0.35,
      // 上下回是老人用得最多的两个操作（广播评书一回三五分钟，
      // 一集接一集地往下听），所以做得比普通按钮更高、字更大。
      child: InkWell(
        onTap: enabled ? onTap : null,
        borderRadius: BorderRadius.circular(18),
        child: Container(
          height: 84,
          decoration: BoxDecoration(
            color: TingColors.surface,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: TingColors.line, width: 1.5),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 40, color: TingColors.ink),
              const SizedBox(width: 8),
              Text(
                label,
                style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w700, color: TingColors.ink),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 「不喜欢这本，换一本」：小一号、灰一点，别抢上一回/下一回的位置。
///
/// 老人拿去听的时候经常碰上"这本听不进去"，让他一键换掉，
/// 比让他退回书架再挑一本要省十几步。
class _SkipBookButton extends StatelessWidget {
  final TingPlayer player;

  const _SkipBookButton({required this.player});

  @override
  Widget build(BuildContext context) {
    return TextButton.icon(
      onPressed: () => _skipBook(context, player),
      style: TextButton.styleFrom(
        minimumSize: const Size.fromHeight(44),
        padding: const EdgeInsets.symmetric(horizontal: 12),
      ),
      icon: const Icon(Icons.swap_horiz_rounded, size: 24, color: TingColors.muted),
      label: const Text(
        '不喜欢这本，换一本',
        style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: TingColors.muted),
      ),
    );
  }
}

/// 跳到书架里的下一本（到底了回到第一本）。
///
/// 不删书、不记黑名单：用户只是"这本听不进去"，换个方向而已，
/// 下次还想听随时能回来。
Future<void> _skipBook(BuildContext context, TingPlayer p) async {
  final cur = p.book;
  if (cur == null) return;

  final shelf = Library.instance.shelf;
  final at = shelf.indexWhere(
    (e) => e.book.id == cur.id && e.book.source == cur.source,
  );

  ShelfItem? next;
  if (at >= 0) {
    // 从当前这本往后找，绕过自己
    for (var k = 1; k < shelf.length; k++) {
      final cand = shelf[(at + k) % shelf.length];
      if (cand.book.id != cur.id || cand.book.source != cur.source) {
        next = cand;
        break;
      }
    }
  } else {
    // 当前这本不在书架里（比如从"推荐一本"直接放起来的），挑第一本别的
    for (final cand in shelf) {
      if (cand.book.id != cur.id || cand.book.source != cur.source) {
        next = cand;
        break;
      }
    }
  }

  if (next != null) {
    final chapters = next.book.chapters;
    final idx = chapters.isEmpty ? 0 : next.chapterIndex.clamp(0, chapters.length - 1);

    // 一次点击就把整本书换掉，代价太大：老人误触之后找不到原来那本，
    // 而且"上次在听"随即变成新书，重开 App 也跟着跑（2026-11-30 姥姥那次）。
    // 所以先问一句"换到哪本"，看清楚再换。
    if (!context.mounted) return;
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('换一本？', style: TextStyle(fontSize: 24, fontWeight: FontWeight.w700)),
        content: Text(
          '现在听：《${cur.title}》\n'
          '换成：《${next!.book.title}》'
          '${chapters.isEmpty ? '' : '（从第 ${idx + 1} 回开始）'}',
          style: const TextStyle(fontSize: 18, height: 1.6),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('不换')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('换这本', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
          ),
        ],
      ),
    );
    if (go != true || !context.mounted) return;

    // 记下换之前的书和位置：误触之后一条「换回去」就能回来
    final prevBook = cur;
    final prevIndex = p.index;
    final prevPos = p.position.inMilliseconds;

    await p.open(next.book, idx, positionMs: next.positionMs, from: 'skipBook');
    AppLog.instance.event(
      'play.skip',
      '换一本：《${prevBook.title}》→《${next.book.title}》',
      data: {'from_index': prevIndex + 1, 'to_index': idx + 1},
    );
    if (!context.mounted) return;
    showTip(
      context,
      '换成了《${next.book.title}》',
      duration: const Duration(seconds: 7),
      action: SnackBarAction(
        label: '换回去',
        onPressed: () => p.open(prevBook, prevIndex, positionMs: prevPos, from: 'skipUndo'),
      ),
    );
    return;
  }

  // 书架里确实没有别的书了 —— 去网上找一本。
  //
  // 原来的做法是弹一句"书架里只有这一本"就结束，等于按钮点了没反应：
  // 老人点"不喜欢"是想**马上听点别的**，不是想听一句解释。
  final result = await _skipToOnline(context, p);
  if (!context.mounted || result == _SkipResult.ok) return;

  if (result == _SkipResult.blocked) {
    showTip(
      context,
      '现在是移动数据，已按设置不联网。连上 WiFi 再换，或者让家里人加一本。',
      duration: const Duration(seconds: 6),
      action: SnackBarAction(
        label: '去添加',
        onPressed: () => Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => const ShelfPage()),
        ),
      ),
    );
    return;
  }

  showTip(
    context,
    '换不了：书架里只有这一本，网上也没找到别的',
    // 带"去添加"按钮，给老人留足看清的时间
    duration: const Duration(seconds: 4),
    action: SnackBarAction(
      label: '去添加',
      onPressed: () => Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => const ShelfPage()),
      ),
    ),
  );
}

/// 书架里没有第二本时，从网络推荐里捞一本。
///
/// 复用"推荐一本"的逻辑：它会排除当前正在播的这本、排除听过的书，
/// 先试书架、再试网络。
enum _SkipResult { ok, none, blocked }

Future<_SkipResult> _skipToOnline(BuildContext context, TingPlayer p) async {
  // 书架里没别的书 = 只能联网找。现在是"按设置不联网"的话，
  // 直接说清楚，别转 25 秒再给一句"网上也没找到"。
  await NetworkGuard.instance.ensureFresh();
  if (NetworkGuard.instance.blocked) {
    NetworkGuard.instance.logDecision('换一本');
    return _SkipResult.blocked;
  }

  var dialogOpen = true;
  // 网络搜索要几秒，挂个遮罩；不 await，否则后面的代码等不到
  unawaited(showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => const _SkipLoadingDialog(),
  ).then((_) => dialogOpen = false));

  void closeDialog() {
    if (dialogOpen && context.mounted) {
      dialogOpen = false;
      Navigator.of(context, rootNavigator: true).pop();
    }
  }

  try {
    final pick = await RecommendService.instance
        .pick()
        .timeout(const Duration(seconds: 25));
    closeDialog();
    if (!context.mounted) return _SkipResult.none;
    if (pick == null) return _SkipResult.none;

    final cur = p.book;
    // 兜底：万一推回来的还是当前这本，别在原地打转
    if (cur != null &&
        pick.book.id == cur.id &&
        pick.book.source == cur.source) {
      return _SkipResult.none;
    }

    await p.open(pick.book, pick.startIndex);
    if (!context.mounted) return _SkipResult.none;
    showTip(context, '换成了《${pick.book.title}》${pick.fromLibrary ? '' : '（网上找的）'}');
    return _SkipResult.ok;
  } on RecommendBlocked {
    closeDialog();
    return _SkipResult.blocked;
  } catch (_) {
    closeDialog();
    return _SkipResult.none;
  }
}

class _SkipLoadingDialog extends StatelessWidget {
  const _SkipLoadingDialog();

  @override
  Widget build(BuildContext context) {
    return const AlertDialog(
      content: Row(
        children: [
          SizedBox(
            width: 28,
            height: 28,
            child: CircularProgressIndicator(strokeWidth: 3),
          ),
          SizedBox(width: 16),
          Expanded(
            child: Text(
              '书架里没有别的书，正在网上找一本…',
              style: TextStyle(fontSize: 17, height: 1.5),
            ),
          ),
        ],
      ),
    );
  }
}

/// 只在底部留一行缓存说明。
///
/// 原来这里还有「定时关闭」和「倍速」两个按钮，实际用不上——
/// 老人不会去调语速，定时关闭也从来没人开。占着屏幕最下面一行，
/// 反而把「上一回 / 下一回」挤小了。撤掉，把空间让给真正的操作。
class _BottomTools extends StatelessWidget {
  final TingPlayer player;

  const _BottomTools({required this.player});

  @override
  Widget build(BuildContext context) {
    final cache = CacheEngine.instance;
    final book = player.book;
    final cached = book == null ? 0 : cache.cachedCount(book.source, book.id);
    final total = book?.chapters.length ?? 0;
    if (total == 0) return const SizedBox.shrink();

    return Text(
      cache.busyKey != null ? '正在缓存 · 已存 $cached/$total 回' : '已存在手机里 $cached/$total 回',
      style: const TextStyle(fontSize: 15, color: TingColors.muted),
    );
  }
}

class _FinishedHint extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
        decoration: BoxDecoration(
          color: TingColors.doneSoft,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Row(
              children: [
                Icon(Icons.check_circle_rounded, color: TingColors.done, size: 26),
                SizedBox(width: 10),
                Expanded(
                  child: Text(
                    '这部书听完了',
                    style: TextStyle(
                      fontSize: T.fontBody,
                      fontWeight: FontWeight.w600,
                      color: TingColors.done,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            // 听完了直接给下一步，别把老人晾在这儿。
            // 只留"去书架"：推荐一本已经收进书架页，主流程不再出现。
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const ShelfPage()),
                ),
                child: const Text(
                  '去书架换一本',
                  style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
