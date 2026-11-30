import 'package:flutter/material.dart';

import '../core/theme/ting_theme.dart';
import '../services/library.dart';
import '../services/nas/nas_source.dart';
import '../services/quark/quark_api.dart';
import '../widgets/common.dart';
import 'add_page.dart';
import 'nas_settings_page.dart';
import 'quark_login_page.dart';

/// 远程评书链接：书从哪儿来，全在这一页。
///
/// 原来设置里有"夸克网盘"和"家里的 NAS"两个分区，家属要分别点进去看。
/// 它们其实是同一件事——**远程的评书来源**，所以并成一页：
/// 上面网盘、下面 NAS，各自一个连接状态 + 一个文件夹/目录。
class SourcesPage extends StatefulWidget {
  const SourcesPage({super.key});

  @override
  State<SourcesPage> createState() => _SourcesPageState();
}

class _SourcesPageState extends State<SourcesPage> {
  @override
  Widget build(BuildContext context) {
    final lib = Library.instance;
    final nas = NasSource.instance;
    final quarkOn = QuarkApi.instance.hasLogin;

    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            const TingBar(title: '远程评书链接'),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(T.pagePad, 0, T.pagePad, 24),
                children: [
                  const Padding(
                    padding: EdgeInsets.only(bottom: 10, left: 4),
                    child: Text(
                      '书放在哪儿，就从哪儿听。两个都设置也行，添加评书时能选。',
                      style: TextStyle(fontSize: 15, height: 1.5, color: TingColors.muted),
                    ),
                  ),

                  const _Section('夸克网盘'),
                  BigRow(
                    title: '登录状态',
                    icon: Icons.account_circle_outlined,
                    value: quarkOn ? '已连接' : '未连接',
                    valueColor: quarkOn ? TingColors.done : TingColors.warn,
                    onTap: () async {
                      if (quarkOn) {
                        await QuarkApi.instance.logout();
                        if (!mounted) return;
                        setState(() {});
                      } else {
                        await Navigator.of(context).push(
                          MaterialPageRoute(builder: (_) => const QuarkLoginPage()),
                        );
                        if (!mounted) return;
                        setState(() {});
                      }
                    },
                  ),
                  const SizedBox(height: 10),
                  BigRow(
                    title: '评书文件夹',
                    icon: Icons.folder_rounded,
                    value: lib.quarkConfigured ? _shortFolder(lib.quarkRootName) : '未选择',
                    onTap: () async {
                      if (!QuarkApi.instance.hasLogin) {
                        await Navigator.of(context).push(
                          MaterialPageRoute(builder: (_) => const QuarkLoginPage()),
                        );
                        if (!mounted) return;
                      }
                      if (!QuarkApi.instance.hasLogin) return;
                      await pickQuarkFolder(context);
                      if (!mounted) return;
                      setState(() {});
                    },
                  ),
                  const SizedBox(height: 6),
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 4),
                    child: Text(
                      '登录用手机号 + 验证码，只存在这台手机上，不会上传。'
                      '换账号要重新选一次文件夹。',
                      style: TextStyle(fontSize: 15, height: 1.5, color: TingColors.muted),
                    ),
                  ),
                  const SizedBox(height: 26),

                  const _Section('家里的 NAS（测试版）'),
                  BigRow(
                    title: '连接状态',
                    icon: Icons.dns_rounded,
                    value: nas.configured ? '已设置 · ${nas.rootName}' : '未设置',
                    valueColor: nas.configured ? TingColors.done : TingColors.warn,
                    onTap: () async {
                      await Navigator.of(context).push(
                        MaterialPageRoute(builder: (_) => const NasSettingsPage()),
                      );
                      if (!mounted) return;
                      setState(() {});
                    },
                  ),
                  const SizedBox(height: 6),
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 4),
                    child: Text(
                      'NAS 要开 WebDAV。手机上填地址、账号、密码，'
                      '连上之后就能像网盘一样添加评书。',
                      style: TextStyle(fontSize: 15, height: 1.5, color: TingColors.muted),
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

  /// 网盘文件夹名可能极长（"(033)评书大全180G+10大名家+3714集"），
  /// 整串塞进设置行会把布局撑坏。这里保留头尾，中间省略。
  String _shortFolder(String name) {
    if (name.length <= 16) return name;
    return '${name.substring(0, 9)}…${name.substring(name.length - 6)}';
  }
}

class _Section extends StatelessWidget {
  const _Section(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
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
}
