import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/theme/ting_theme.dart';
import '../services/app_log.dart';
import '../services/family.dart';
import '../services/log_reporter.dart';
import '../widgets/common.dart';

/// 家庭：远程恢复、推送、看日志的**前提**。
///
/// - 创建：生成 8 位家庭码（数字+字母+特殊字符），长期有效
/// - 加入：输入家里那位的家庭码
/// - 只有同一家庭的设备能相互管理；没有家庭 → 看不到服务器上的任何日志
/// - 我这台是超管（服务器白名单），不加入家庭也能看全部
class FamilyPage extends StatefulWidget {
  const FamilyPage({super.key});

  @override
  State<FamilyPage> createState() => _FamilyPageState();
}

class _FamilyPageState extends State<FamilyPage> {
  @override
  void initState() {
    super.initState();
    Family.instance.addListener(_onChanged);
    unawaited(Family.instance.refresh());
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    Family.instance.removeListener(_onChanged);
    super.dispose();
  }

  Future<void> _create() async {
    final ctrl = TextEditingController(text: '我的家');
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('给这个家起个名字', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          style: const TextStyle(fontSize: 20),
          decoration: const InputDecoration(border: OutlineInputBorder()),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('创建', style: TextStyle(fontWeight: FontWeight.w700)),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (name == null || !mounted) return;
    final ok = await Family.instance.create(name);
    if (!mounted) return;
    if (!ok) showTip(context, Family.instance.lastError.isEmpty ? '创建失败' : Family.instance.lastError);
  }

  Future<void> _join() async {
    final ctrl = TextEditingController();
    final code = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('输入家庭码', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '家里已经建过家庭的那台手机上有 8 位家庭码：数字 + 字母，不分大小写。',
              style: TextStyle(fontSize: 15, height: 1.5, color: TingColors.muted),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: ctrl,
              autofocus: true,
              autocorrect: false,
              enableSuggestions: false,
              textCapitalization: TextCapitalization.characters,
              style: const TextStyle(fontSize: 24, letterSpacing: 4),
              decoration: const InputDecoration(
                hintText: '例如 K7M2QP9X',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('加入', style: TextStyle(fontWeight: FontWeight.w700)),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (code == null || code.isEmpty || !mounted) return;
    final ok = await Family.instance.join(code);
    if (!mounted) return;
    if (!ok) {
      showTip(context, Family.instance.lastError.isEmpty ? '加入失败' : Family.instance.lastError);
    } else {
      showTip(context, '已加入「${Family.instance.familyName}」');
    }
  }

  /// 加设备：先从"还没归属家庭"的列表里选（家属根本看不到设备号，
  /// 手输等于不可用），选不到再手输。
  Future<void> _addDevice() async {
    final list = await Family.instance.candidates();
    if (!mounted) return;

    Object? picked;   // RemoteDevice 选中的设备；String 手输的设备号
    if (list.isEmpty) {
      picked = await _askDeviceId();
    } else {
      picked = await showDialog<Object?>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('加哪一台？', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
          content: SizedBox(
            width: double.maxFinite,
            height: 340,
            child: ListView.separated(
              itemCount: list.length,
              separatorBuilder: (_, __) => const Divider(height: 1),
              itemBuilder: (_, i) {
                final d = list[i];
                return ListTile(
                  title: Text(d.label, style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w600)),
                  subtitle: Text(
                    [d.model, if (d.versionName.isNotEmpty) 'v${d.versionName}']
                        .where((e) => e.isNotEmpty)
                        .join(' · '),
                    style: const TextStyle(fontSize: 14),
                  ),
                  onTap: () => Navigator.pop(ctx, d),
                );
              },
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
            TextButton(
              onPressed: () async {
                final id = await _askDeviceId();
                if (ctx.mounted) Navigator.pop(ctx, id);
              },
              child: const Text('手动输入设备号'),
            ),
          ],
        ),
      );
    }
    if (picked == null || !mounted) return;

    String deviceId;
    String suggestName;
    if (picked is RemoteDevice) {
      deviceId = picked.deviceId;
      suggestName = picked.label;
    } else {
      deviceId = '$picked'.trim();
      suggestName = '';
    }
    if (deviceId.isEmpty) return;

    final name = await _askAlias(suggestName);
    if (name == null || !mounted) return;
    final done = await Family.instance.addDevice(deviceId, name: name);
    if (!mounted) return;
    showTip(context, done ? '已加入家庭' : (Family.instance.lastError.isEmpty ? '添加失败' : Family.instance.lastError));
  }

  Future<String?> _askDeviceId() async {
    final ctrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('填设备号', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
        content: TextField(
          controller: ctrl,
          autocorrect: false,
          style: const TextStyle(fontSize: 18),
          decoration: const InputDecoration(
            hintText: '在那台手机的 设置 → 设备日志 里能看到',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('下一步')),
        ],
      ),
    );
    final v = ctrl.text.trim();
    ctrl.dispose();
    if (ok != true || v.isEmpty) return null;
    return v;
  }

  /// 备注名可留空 —— 留空就用设备自己的名字（机型/家属改过的名）
  Future<String?> _askAlias(String suggest) async {
    final ctrl = TextEditingController(text: suggest);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('叫它什么？', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          style: const TextStyle(fontSize: 20),
          decoration: const InputDecoration(
            labelText: '备注名（可留空）',
            hintText: '如：姥姥',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('加入')),
        ],
      ),
    );
    final v = ctrl.text.trim();
    ctrl.dispose();
    if (ok != true) return null;
    // 备注名和它自己的名字一样就没必要存别名
    return v == suggest ? '' : v;
  }

  Future<void> _remove(FamilyMember m) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('从家庭移除？', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
        content: Text(
          '移除后你就看不到这台设备、也不能远程操作它。\n'
          '它自己的听书和上报不受影响。',
          style: const TextStyle(fontSize: 17, height: 1.5),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('移除', style: TextStyle(color: TingColors.warn, fontWeight: FontWeight.w700)),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final done = await Family.instance.removeDevice(m.deviceId);
    if (!mounted) return;
    showTip(context, done ? '已移除' : (Family.instance.lastError.isEmpty ? '移除失败' : Family.instance.lastError));
  }

  @override
  Widget build(BuildContext context) {
    final f = Family.instance;
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            const TingBar(title: '家庭'),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(T.pagePad, 0, T.pagePad, 24),
                children: [
                  if (f.isSuper) ...[
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: TingColors.primarySoft,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Row(
                        children: [
                          Icon(Icons.verified_user_rounded, size: 24, color: TingColors.primary),
                          SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              '本机是最高管理权限：不加入家庭也能看全部设备、操作任意手机',
                              style: TextStyle(fontSize: 15, height: 1.5, color: TingColors.primary),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                  ],
                  if (!f.hasFamily) _notJoined(f) else _joined(f),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 8 位码中间加个空格，老人念、家人抄都省事（K7M2 QP9X）
  String _spaced(String code) {
    if (code.length != 8) return code;
    return '${code.substring(0, 4)} ${code.substring(4)}';
  }

  Widget _notJoined(Family f) {
    return Column(
      children: [
        const Padding(
          padding: EdgeInsets.only(top: 8, bottom: 20),
          child: Text(
            '远程恢复、看日志都需要家庭。\n先在家里人那台上创建，再在自己这台加入。',
            style: TextStyle(fontSize: 16, height: 1.6, color: TingColors.muted),
          ),
        ),
        SizedBox(
          width: double.infinity,
          child: FilledButton(
            onPressed: f.busy ? null : _create,
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(T.buttonHeight)),
            child: const Text('创建家庭', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
          ),
        ),
        const SizedBox(height: 12),
        SizedBox(
          width: double.infinity,
          child: OutlinedButton(
            onPressed: f.busy ? null : _join,
            style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(T.buttonHeight)),
            child: const Text('加入家庭（输入家庭码）', style: TextStyle(fontSize: 20)),
          ),
        ),
        if (f.lastError.isNotEmpty) ...[
          const SizedBox(height: 14),
          Text(
            f.lastError,
            style: const TextStyle(fontSize: 15, color: TingColors.warn, height: 1.5),
          ),
        ],
      ],
    );
  }

  Widget _joined(Family f) {
    final owner = f.role == 'owner' || f.isSuper;
    // 加设备：服务端对 owner/admin 都放行，客户端之前只给 owner 显示按钮，
    // 结果用家庭码加入的家属（admin）看不到入口。
    final canAdd = owner || f.role == 'admin';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: TingColors.surface,
            borderRadius: BorderRadius.circular(T.radius),
            border: Border.all(color: TingColors.line),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                f.familyName.isEmpty ? '我的家' : f.familyName,
                style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 4),
              Text(
                '本机：${f.role == 'owner' ? '创建者' : (f.role == 'admin' ? '管理员' : '家人设备')}'
                ' · ${f.members.length} 台设备',
                style: const TextStyle(fontSize: 15, color: TingColors.muted),
              ),
              if (f.code.isNotEmpty) ...[
                const SizedBox(height: 14),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '家庭码  ${_spaced(f.code)}',
                        style: const TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 3,
                          color: TingColors.primary,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: '复制',
                      onPressed: () async {
                        await Clipboard.setData(ClipboardData(text: f.code));
                        if (!mounted) return;
                        showTip(context, '家庭码已复制，发给家里人');
                      },
                      icon: const Icon(Icons.copy_rounded, size: 22),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 22),
        const Padding(
          padding: EdgeInsets.only(bottom: 10, left: 4),
          child: Text(
            '家里的设备',
            style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: TingColors.muted, letterSpacing: 1),
          ),
        ),
        for (final m in f.members)
          Container(
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              color: TingColors.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: TingColors.line),
            ),
            child: Row(
              children: [
                const Icon(Icons.devices_other_rounded, size: 22, color: TingColors.muted),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        m.name.isEmpty ? m.shortId : m.name,
                        style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
                      ),
                      Text(
                        '${m.roleText}${m.deviceId == AppLog.instance.deviceId ? ' · 本机' : ''}',
                        style: const TextStyle(fontSize: 13, color: TingColors.muted),
                      ),
                    ],
                  ),
                ),
                if (owner && m.deviceId != AppLog.instance.deviceId && m.role != 'owner')
                  TextButton(
                    onPressed: () => _remove(m),
                    child: const Text('移除', style: TextStyle(fontSize: 15, color: TingColors.warn)),
                  ),
              ],
            ),
          ),
        const SizedBox(height: 12),
        if (canAdd)
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: f.busy ? null : _addDevice,
              icon: const Icon(Icons.add_rounded, size: 22),
              style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(54)),
              label: const Text('把别的设备加进来', style: TextStyle(fontSize: 18)),
            ),
          ),
        if (!f.isSuper) ...[
          const SizedBox(height: 18),
          Center(
            child: TextButton(
              onPressed: () async {
                final ok = await Family.instance.leave();
                if (!mounted) return;
                if (ok) showTip(context, '已退出家庭');
              },
              child: const Text('退出家庭', style: TextStyle(fontSize: 16, color: TingColors.muted)),
            ),
          ),
        ],
        if (f.lastError.isNotEmpty) ...[
          const SizedBox(height: 10),
          Text(f.lastError, style: const TextStyle(fontSize: 14, color: TingColors.warn)),
        ],
      ],
    );
  }
}
