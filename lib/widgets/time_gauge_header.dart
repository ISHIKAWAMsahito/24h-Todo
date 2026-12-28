import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/reset_settings.dart';

/// 残り時間カウンター、設定ミニボタン、発光プログレスバー、計器目盛り線を描画するヘッダー。
class TimeGaugeHeader extends StatelessWidget {
  const TimeGaugeHeader({
    super.key,
    required this.remaining,
    required this.progress,
    required this.isWaiting,
    required this.isWarning,
    this.settings = ResetSettings.defaults,
    this.isCompact = false,
    required this.onTapSettings,
  });

  static const Color cyanAccent = Color(0xFF00E5FF);
  static const Color amberAccent = Color(0xFFFF9100);
  static const List<String> _jpFontFallback = <String>[
    'Noto Sans CJK JP',
    'Noto Sans JP',
    'Hiragino Sans',
    'sans-serif',
  ];

  final Duration remaining;
  final double progress;
  final bool isWaiting;
  final bool isWarning;
  final ResetSettings settings;
  final bool isCompact;
  final VoidCallback onTapSettings;

  Color get _accentColor => isWarning ? amberAccent : cyanAccent;

  static String formatDuration(
    Duration duration, {
    Duration maxDuration = const Duration(hours: 24),
  }) {
    final totalSeconds = duration.inSeconds.clamp(0, maxDuration.inSeconds);
    final hours = totalSeconds ~/ 3600;
    final minutes = (totalSeconds % 3600) ~/ 60;
    final seconds = totalSeconds % 60;
    final hh = hours.toString().padLeft(2, '0');
    final mm = minutes.toString().padLeft(2, '0');
    final ss = seconds.toString().padLeft(2, '0');
    return '$hh:$mm:$ss';
  }

  String get _statusLabel {
    if (isWaiting) {
      return '待機中（登録で${settings.hours}h開始）';
    }
    if (settings.isIndividual) {
      return '最短リセットまで';
    }
    return settings.interval == ResetInterval.hours24
        ? '本日の残り時間'
        : '12hの残り時間';
  }

  @override
  Widget build(BuildContext context) {
    final accent = _accentColor;
    final clampedProgress = progress.clamp(0.0, 1.0);
    final statusLabel = _statusLabel;
    final timeText = isWaiting
        ? formatDuration(
            settings.cycleDuration,
            maxDuration: settings.cycleDuration,
          )
        : formatDuration(
            remaining,
            maxDuration: settings.cycleDuration,
          );

    return Container(
      padding: isCompact
          ? const EdgeInsets.fromLTRB(16, 8, 16, 6)
          : const EdgeInsets.fromLTRB(16, 12, 16, 10),
      decoration: const BoxDecoration(
        color: Color(0xFF060709),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: <Widget>[
              // 状態パイロットランプ + ラベル
              Container(
                width: 6,
                height: 6,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: isWaiting ? const Color(0xFF4B5563) : accent,
                  boxShadow: isWaiting
                      ? const <BoxShadow>[]
                      : <BoxShadow>[
                          BoxShadow(
                            color: accent.withValues(alpha: 0.75),
                            blurRadius: 6,
                            spreadRadius: 0.5,
                          ),
                        ],
                ),
              ),
              const SizedBox(width: 7),
              Expanded(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    statusLabel,
                    maxLines: 1,
                    softWrap: false,
                    style: TextStyle(
                      color: isWaiting
                          ? const Color(0xFF7D8796)
                          : const Color(0xFFB7C2D1),
                      fontSize: isCompact ? 11.5 : 12,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.4,
                      fontFamilyFallback: _jpFontFallback,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              // 等幅タブラー数字の残り時間表示
              Text(
                timeText,
                maxLines: 1,
                softWrap: false,
                style: TextStyle(
                  color: isWaiting ? const Color(0xFF8B95A5) : accent,
                  fontSize: isCompact ? 18 : 20,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.0,
                  fontFamily: 'monospace',
                  fontFeatures: const <FontFeature>[
                    FontFeature.tabularFigures(),
                  ],
                  shadows: isWaiting
                      ? const <Shadow>[]
                      : <Shadow>[
                          Shadow(
                            color: accent.withValues(alpha: 0.45),
                            blurRadius: 8,
                          ),
                        ],
                ),
              ),
              const SizedBox(width: 8),
              _SettingsKeyButton(
                key: const Key('settings_button'),
                isCompact: isCompact,
                onTap: onTapSettings,
              ),
            ],
          ),
          SizedBox(height: isCompact ? 6 : 10),
          // 発光プログレスバー（凹みレール + 発光ゲージ）
          Container(
            height: isCompact ? 6 : 8,
            decoration: BoxDecoration(
              color: const Color(0xFF0B0D10),
              borderRadius: BorderRadius.circular(4),
              border: Border.all(
                color: const Color(0xFF1C212A),
                width: 1,
              ),
            ),
            child: LayoutBuilder(
              builder: (BuildContext context, BoxConstraints constraints) {
                final barWidth = constraints.maxWidth * clampedProgress;
                return Align(
                  alignment: Alignment.centerLeft,
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 280),
                    curve: Curves.easeOut,
                    width: barWidth,
                    height: double.infinity,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(3),
                      gradient: LinearGradient(
                        colors: isWaiting
                            ? <Color>[
                                accent.withValues(alpha: 0.35),
                                accent.withValues(alpha: 0.65),
                              ]
                            : <Color>[
                                accent.withValues(alpha: 0.72),
                                accent,
                              ],
                      ),
                      boxShadow: <BoxShadow>[
                        BoxShadow(
                          color: accent.withValues(
                            alpha: isWaiting ? 0.22 : 0.55,
                          ),
                          blurRadius: 8,
                          spreadRadius: 0.5,
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
          SizedBox(height: isCompact ? 3 : 4),
          // 計器風の細かい目盛り線
          SizedBox(
            height: isCompact ? 8 : 11,
            child: CustomPaint(
              painter: _GaugeTicksPainter(
                progress: clampedProgress,
                accentColor: accent,
                isWaiting: isWaiting,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// ヘッダー右端の常設・計器小型ボタン風「設定」スイッチ。
class _SettingsKeyButton extends StatelessWidget {
  const _SettingsKeyButton({
    super.key,
    this.isCompact = false,
    required this.onTap,
  });

  final bool isCompact;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () {
          HapticFeedback.lightImpact();
          onTap();
        },
        borderRadius: BorderRadius.circular(6),
        splashColor: const Color(0xFF00E5FF).withValues(alpha: 0.16),
        highlightColor: const Color(0xFFFFFFFF).withValues(alpha: 0.06),
        child: Ink(
          padding: EdgeInsets.symmetric(
            horizontal: 7,
            vertical: isCompact ? 4 : 5,
          ),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(6),
            gradient: const LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: <Color>[
                Color(0xFF222730),
                Color(0xFF14181F),
              ],
            ),
            border: Border.all(
              color: const Color(0xFF343C4A),
              width: 1,
            ),
            boxShadow: const <BoxShadow>[
              BoxShadow(
                color: Color(0xB3000000),
                offset: Offset(0, 2),
                blurRadius: 4,
              ),
            ],
          ),
          child: const Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                Icons.tune_rounded,
                size: 13,
                color: Color(0xFFC9D3E0),
              ),
              SizedBox(width: 4),
              Text(
                '設定',
                maxLines: 1,
                softWrap: false,
                style: TextStyle(
                  color: Color(0xFFC9D3E0),
                  fontSize: 10.5,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.3,
                  height: 1.1,
                  fontFamilyFallback: TimeGaugeHeader._jpFontFallback,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// プログレスバー直下に計器風の目盛り線を描画する CustomPainter。
class _GaugeTicksPainter extends CustomPainter {
  const _GaugeTicksPainter({
    required this.progress,
    required this.accentColor,
    required this.isWaiting,
  });

  final double progress;
  final Color accentColor;
  final bool isWaiting;

  @override
  void paint(Canvas canvas, Size size) {
    const int totalDivisions = 48; // 24h時は30分刻み、12h時は15分刻みの計器スケール
    final activeLimitX = size.width * progress;

    final inactiveMajorPaint = Paint()
      ..color = const Color(0xFF2A313D)
      ..strokeWidth = 1.2
      ..strokeCap = StrokeCap.square;

    final inactiveMinorPaint = Paint()
      ..color = const Color(0xFF1B2029)
      ..strokeWidth = 1.0
      ..strokeCap = StrokeCap.square;

    final activeMajorPaint = Paint()
      ..color = accentColor.withValues(alpha: isWaiting ? 0.38 : 0.72)
      ..strokeWidth = 1.2
      ..strokeCap = StrokeCap.square;

    final activeMinorPaint = Paint()
      ..color = accentColor.withValues(alpha: isWaiting ? 0.2 : 0.36)
      ..strokeWidth = 1.0
      ..strokeCap = StrokeCap.square;

    for (int i = 0; i <= totalDivisions; i++) {
      final ratio = i / totalDivisions;
      final x = ratio * size.width;
      final isMajor = i % 12 == 0; // 25%ごと（24h: 6h / 12h: 3h）
      final isMedium = !isMajor && i % 6 == 0; // 12.5%ごと（警告閾値に一致）
      final double tickHeight = isMajor
          ? size.height
          : (isMedium ? size.height * 0.68 : size.height * 0.42);

      final isActive = x <= activeLimitX + 0.5;
      final Paint paint;
      if (isMajor || isMedium) {
        paint = isActive ? activeMajorPaint : inactiveMajorPaint;
      } else {
        paint = isActive ? activeMinorPaint : inactiveMinorPaint;
      }

      canvas.drawLine(Offset(x, 0), Offset(x, tickHeight), paint);
    }
  }

  @override
  bool shouldRepaint(covariant _GaugeTicksPainter oldDelegate) {
    return oldDelegate.progress != progress ||
        oldDelegate.accentColor != accentColor ||
        oldDelegate.isWaiting != isWaiting;
  }
}
