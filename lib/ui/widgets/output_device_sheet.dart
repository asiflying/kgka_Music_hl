import 'dart:async';

import 'package:flutter/material.dart';

import '../../controllers/player_controller.dart';
import '../../services/xiaoya_output_service.dart';
import '../design_tokens.dart';
import 'toast.dart';

Future<void> showOutputDeviceSheet({
  required BuildContext context,
  required PlayerController player,
}) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    backgroundColor: Theme.of(context).colorScheme.surface,
    builder: (context) => Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: _OutputDeviceSheet(player: player),
    ),
  );
}

class _OutputDeviceSheet extends StatefulWidget {
  const _OutputDeviceSheet({required this.player});

  final PlayerController player;

  @override
  State<_OutputDeviceSheet> createState() => _OutputDeviceSheetState();
}

class _OutputDeviceSheetState extends State<_OutputDeviceSheet> {
  late final TextEditingController _urlController;
  bool _testing = false;
  bool _switching = false;
  double? _draggingVolume;

  XiaoyaOutputService get _xiaoya => widget.player.xiaoya;

  @override
  void initState() {
    super.initState();
    _urlController = TextEditingController(text: _xiaoya.baseUrl);
    _xiaoya.addListener(_onUpdate);
    unawaited(_xiaoya.testConnection());
  }

  @override
  void dispose() {
    _xiaoya.removeListener(_onUpdate);
    _urlController.dispose();
    super.dispose();
  }

  void _onUpdate() {
    if (mounted) setState(() {});
  }

  Future<void> _selectTarget(AudioOutputTarget target) async {
    if (_switching) return;
    setState(() => _switching = true);
    try {
      if (target == AudioOutputTarget.xiaoya) {
        await _xiaoya.setBaseUrl(_urlController.text);
      }
      final err = await widget.player.setOutputTarget(target);
      if (!mounted) return;
      if (err != null && err.isNotEmpty) {
        Toast.show(err, type: ToastType.error);
      } else {
        Toast.show(
          target == AudioOutputTarget.xiaoya ? '已切换至小雅音箱播放' : '已切换至手机扬声器播放',
          type: ToastType.success,
        );
      }
    } finally {
      if (mounted) setState(() => _switching = false);
    }
  }

  Future<void> _testConnection() async {
    if (_testing) return;
    setState(() => _testing = true);
    try {
      await _xiaoya.setBaseUrl(_urlController.text);
      final ok = await _xiaoya.testConnection();
      if (!mounted) return;
      Toast.show(
        ok ? '已连接到小雅音箱' : (_xiaoya.lastError ?? '无法连接到小雅音箱'),
        type: ok ? ToastType.success : ToastType.error,
      );
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final isXiaoya = _xiaoya.isXiaoya;
    final connected = _xiaoya.connected;
    final vol = _draggingVolume ?? _xiaoya.volume.toDouble();

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * .85,
        ),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.speaker_rounded, color: colorScheme.primary),
                  const SizedBox(width: 10),
                  Text(
                    '播放输出设备',
                    style: textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const Spacer(),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: (connected ? Colors.green : colorScheme.outline)
                          .withValues(alpha: .14),
                      borderRadius: BorderRadius.circular(AppRadius.pill),
                    ),
                    child: Text(
                      connected ? '小雅在线' : '未连接',
                      style: textTheme.labelSmall?.copyWith(
                        color: connected
                            ? Colors.green.shade700
                            : colorScheme.onSurfaceVariant,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              _DeviceOptionTile(
                icon: Icons.phone_android_rounded,
                title: '手机扬声器 / 耳机',
                subtitle: '使用本机播放，支持离线与本地音乐',
                selected: !isXiaoya,
                busy: _switching && !isXiaoya,
                onTap: () => _selectTarget(AudioOutputTarget.phone),
              ),
              const SizedBox(height: 10),
              _DeviceOptionTile(
                icon: Icons.speaker_rounded,
                title: '小雅 Home 音箱',
                subtitle: connected
                    ? (_xiaoya.takenOverByOther &&
                              (_xiaoya.lastStatus?.title.isNotEmpty ?? false)
                          ? '当前由其他设备播放：${_xiaoya.lastStatus!.title}'
                          : '局域网直连 · 支持酷狗 128K / 320K / FLAC')
                    : (_xiaoya.lastError ?? '点击连接并切换至音箱播放'),
                selected: isXiaoya,
                busy: _switching && isXiaoya,
                onTap: () => _selectTarget(AudioOutputTarget.xiaoya),
              ),
              const SizedBox(height: 16),
              DecoratedBox(
                decoration: BoxDecoration(
                  color: colorScheme.surfaceContainer,
                  borderRadius: BorderRadius.circular(AppRadius.md),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '音箱地址',
                        style: textTheme.labelLarge?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _urlController,
                              keyboardType: TextInputType.url,
                              decoration: InputDecoration(
                                isDense: true,
                                hintText: XiaoyaOutputService.defaultBaseUrl,
                                border: OutlineInputBorder(
                                  borderRadius:
                                      BorderRadius.circular(AppRadius.sm),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          FilledButton.tonal(
                            onPressed: _testing ? null : _testConnection,
                            child: Text(_testing ? '测试中' : '测试连接'),
                          ),
                        ],
                      ),
                      if (connected || isXiaoya) ...[
                        const SizedBox(height: 14),
                        Row(
                          children: [
                            Icon(
                              Icons.volume_up_rounded,
                              size: 20,
                              color: colorScheme.onSurfaceVariant,
                            ),
                            const SizedBox(width: 8),
                            Text(
                              '小雅音量',
                              style: textTheme.bodyMedium?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const Spacer(),
                            Text(
                              '${vol.round()}%',
                              style: textTheme.labelMedium?.copyWith(
                                color: colorScheme.primary,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                        Slider(
                          value: vol.clamp(0, 100),
                          min: 0,
                          max: 100,
                          onChanged: (v) => setState(() => _draggingVolume = v),
                          onChangeEnd: (v) {
                            setState(() => _draggingVolume = null);
                            unawaited(_xiaoya.setVolume(v.round()));
                          },
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DeviceOptionTile extends StatelessWidget {
  const _DeviceOptionTile({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.selected,
    required this.busy,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final bool selected;
  final bool busy;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Material(
      color: selected
          ? colorScheme.primaryContainer.withValues(alpha: .65)
          : colorScheme.surfaceContainer,
      borderRadius: BorderRadius.circular(AppRadius.md),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadius.md),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
          child: Row(
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: selected
                      ? colorScheme.primary
                      : colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  icon,
                  color: selected
                      ? colorScheme.onPrimary
                      : colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: Theme.of(context).textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              if (busy)
                const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              else if (selected)
                Icon(Icons.check_circle_rounded, color: colorScheme.primary)
              else
                Icon(
                  Icons.circle_outlined,
                  color: colorScheme.outlineVariant,
                ),
            ],
          ),
        ),
      ),
    );
  }
}
