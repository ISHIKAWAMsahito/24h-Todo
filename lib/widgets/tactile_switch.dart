import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/todo_state.dart';
import 'time_gauge_header.dart';

/// 工業用ハードウェアの物理スイッチ盤を模した単一タスクスロット。
class TactileSwitch extends StatelessWidget {
  const TactileSwitch({
    super.key,
    required this.index,
    required this.slot,
    required this.accentColor,
    this.remaining,
    this.maxDuration = const Duration(hours: 24),
    this.isRemainingWarning = false,
    required this.onTapEmpty,
    required this.onToggle,
    required this.onLongPress,
  });

  static const Duration _pressAnimationDuration = Duration(milliseconds: 120);
  static const Color activeTitleColor = Color(0xFFF3F6FA);
  static const Color completedTitleColor = Color(0xFF94A0B2);
  static const List<String> _jpFontFallback = <String>[
    'Noto Sans CJK JP',
    'Noto Sans JP',
    'Hiragino Sans',
    'sans-serif',
  ];

  final int index;
  final TodoSlot slot;
  final Color accentColor;
  final Duration? remaining;
  final Duration maxDuration;
  final bool isRemainingWarning;
  final VoidCallback onTapEmpty;
  final VoidCallback onToggle;
  final VoidCallback onLongPress;

  String get _slotNumber => (index + 1).toString().padLeft(2, '0');

  @override
  Widget build(BuildContext context) {
    if (slot.isEmpty) {
      return _buildEmptyPanel();
    }
    return _buildOccupiedSwitch();
  }

  /// 空きスロット（EMPTY）：暗い凹みパネル。
  Widget _buildEmptyPanel() {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double maxHeight = constraints.maxHeight;
        final bool isVeryCompact = maxHeight.isFinite && maxHeight < 58;
        final bool isCompact = maxHeight.isFinite && maxHeight < 76;
        final double verticalPadding = isVeryCompact ? 4 : (isCompact ? 6 : 10);
        final double horizontalPadding = isVeryCompact ? 12 : 16;
        final double slotCodeWidth = isVeryCompact ? 56 : 64;
        final double promptInset = isVeryCompact ? 60 : 68;
        final double promptFontSize = isVeryCompact ? 13 : 14;

        return Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: () {
              HapticFeedback.selectionClick();
              onTapEmpty();
            },
            borderRadius: BorderRadius.circular(12),
            splashColor: accentColor.withValues(alpha: 0.08),
            highlightColor: const Color(0xFFFFFFFF).withValues(alpha: 0.03),
            child: Ink(
              decoration: BoxDecoration(
                color: const Color(0xFF0B0D10),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: const Color(0xFF1D222A),
                  width: 1,
                ),
              ),
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: horizontalPadding,
                  vertical: verticalPadding,
                ),
                child: Stack(
                  alignment: Alignment.center,
                  children: <Widget>[
                    Align(
                      alignment: Alignment.centerLeft,
                      child: SizedBox(
                        width: slotCodeWidth,
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: Text(
                            '$_slotNumber //',
                            maxLines: 1,
                            softWrap: false,
                            style: const TextStyle(
                              color: Color(0xFF2A313C),
                              fontSize: 20,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 1.0,
                              fontFamily: 'monospace',
                              fontFeatures: <FontFeature>[
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                    Padding(
                      padding: EdgeInsets.symmetric(horizontal: promptInset),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          '＋ タスクを登録',
                          maxLines: 1,
                          softWrap: false,
                          style: TextStyle(
                            color: const Color(0xFF535D6C),
                            fontSize: promptFontSize,
                            fontWeight: FontWeight.w600,
                            letterSpacing: 0.6,
                            fontFamilyFallback: _jpFontFallback,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// 登録済みスイッチ（ACTIVE / COMPLETED）：物理ボタンの浮き出し・押し込み表現。
  Widget _buildOccupiedSwitch() {
    final isCompleted = slot.isCompleted;
    final title = slot.title ?? '';

    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double maxHeight = constraints.maxHeight;
        final bool isVeryCompact = maxHeight.isFinite && maxHeight < 58;
        final bool isCompact = maxHeight.isFinite && maxHeight < 76;
        final bool isSingleLineTitle = maxHeight.isFinite && maxHeight < 46;
        final double verticalPadding = isVeryCompact ? 4 : (isCompact ? 6 : 10);
        final double leftPadding = isVeryCompact ? 12 : 16;
        final double rightPadding = isVeryCompact ? 12 : 14;
        final double slotColumnWidth = isVeryCompact ? 58 : 66;
        final double columnGap = isVeryCompact ? 6 : 8;
        final double titleFontSize =
            isVeryCompact ? 13.5 : (isCompact ? 15.0 : 16.5);
        final double titleLineHeight =
            isVeryCompact ? 1.15 : (isCompact ? 1.22 : 1.32);
        final double badgeFontSize = isVeryCompact ? 9.5 : 10.5;
        final EdgeInsets badgePadding = isVeryCompact
            ? const EdgeInsets.symmetric(horizontal: 5, vertical: 1)
            : const EdgeInsets.symmetric(horizontal: 7, vertical: 2);

        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {
            HapticFeedback.mediumImpact();
            onToggle();
          },
          onLongPress: () {
            HapticFeedback.heavyImpact();
            onLongPress();
          },
          child: AnimatedContainer(
            duration: _pressAnimationDuration,
            curve: Curves.easeOutCubic,
            transform: Matrix4.translationValues(0, isCompleted ? 1.5 : 0, 0),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: isCompleted
                    ? const <Color>[
                        Color(0xFF0E1014),
                        Color(0xFF0E1014),
                      ]
                    : const <Color>[
                        Color(0xFF232830),
                        Color(0xFF171A20),
                      ],
              ),
              border: Border.all(
                color: isCompleted
                    ? const Color(0xFF181C23)
                    : const Color(0xFF2B313C),
                width: 1,
              ),
              boxShadow: isCompleted
                  ? const <BoxShadow>[]
                  : const <BoxShadow>[
                      BoxShadow(
                        color: Color(0xE0000000),
                        offset: Offset(0, 6),
                        blurRadius: 10,
                        spreadRadius: -1,
                      ),
                      BoxShadow(
                        color: Color(0x99000000),
                        offset: Offset(0, 2),
                        blurRadius: 3,
                      ),
                    ],
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(11),
              child: Stack(
                children: <Widget>[
                  // 上辺の物理ハイライト線（未完了時のみ点灯、完了時は消灯して沈み込みを表現）
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    height: 1.5,
                    child: AnimatedOpacity(
                      duration: _pressAnimationDuration,
                      opacity: isCompleted ? 0.0 : 1.0,
                      child: const ColoredBox(color: Color(0xFF3A414D)),
                    ),
                  ),
                  // 押し込み時の上辺内側シャドウライン
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    height: 2,
                    child: AnimatedOpacity(
                      duration: _pressAnimationDuration,
                      opacity: isCompleted ? 1.0 : 0.0,
                      child: const ColoredBox(color: Color(0xFF080A0D)),
                    ),
                  ),
                  // メインコンテンツ：左のスロット番号 + 中央のタスク名 + 右端インジケーター列
                  // （LEDドットと「完了」バッジを独立カラムに分離し、2行目テキストとの重なりを防ぐ）
                  Padding(
                    padding: EdgeInsets.fromLTRB(
                      leftPadding,
                      verticalPadding,
                      rightPadding,
                      verticalPadding,
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        SizedBox(
                          width: slotColumnWidth,
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.centerLeft,
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  Text.rich(
                                    maxLines: 1,
                                    softWrap: false,
                                    TextSpan(
                                      children: <InlineSpan>[
                                        TextSpan(
                                          text: _slotNumber,
                                          style: TextStyle(
                                            color: isCompleted
                                                ? const Color(0xFF535D6C)
                                                : const Color(0xFFB8C2D1),
                                            fontSize: 22,
                                            fontWeight: FontWeight.w800,
                                            letterSpacing: 0.8,
                                            fontFamily: 'monospace',
                                            fontFeatures: const <FontFeature>[
                                              FontFeature.tabularFigures(),
                                            ],
                                          ),
                                        ),
                                        TextSpan(
                                          text: ' //',
                                          style: TextStyle(
                                            color: isCompleted
                                                ? const Color(0xFF3A4250)
                                                : accentColor.withValues(
                                                    alpha: 0.72,
                                                  ),
                                            fontSize: 15,
                                            fontWeight: FontWeight.w700,
                                            fontFamily: 'monospace',
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  if (remaining != null) ...<Widget>[
                                    const SizedBox(height: 2),
                                    Text(
                                      TimeGaugeHeader.formatDuration(
                                        remaining!,
                                        maxDuration: maxDuration,
                                      ),
                                      key: Key('slot_remaining_$index'),
                                      maxLines: 1,
                                      softWrap: false,
                                      style: TextStyle(
                                        color: isRemainingWarning
                                            ? TimeGaugeHeader.amberAccent
                                            : (isCompleted
                                                ? const Color(0xFF6B7687)
                                                : const Color(0xFF8C9AB0)),
                                        fontSize: 10.5,
                                        fontWeight: FontWeight.w700,
                                        letterSpacing: 0.4,
                                        height: 1.1,
                                        fontFamily: 'monospace',
                                        fontFeatures: const <FontFeature>[
                                          FontFeature.tabularFigures(),
                                        ],
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        ),
                        SizedBox(width: columnGap),
                        Expanded(
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: AnimatedDefaultTextStyle(
                              duration: _pressAnimationDuration,
                              curve: Curves.easeOutCubic,
                              style: TextStyle(
                                color: isCompleted
                                    ? completedTitleColor
                                    : activeTitleColor,
                                fontSize: titleFontSize,
                                fontWeight: FontWeight.w700,
                                height: titleLineHeight,
                                letterSpacing: 0.2,
                                decoration: isCompleted
                                    ? TextDecoration.lineThrough
                                    : TextDecoration.none,
                                decorationColor:
                                    completedTitleColor.withValues(alpha: 0.45),
                                decorationThickness: 1.5,
                                fontFamilyFallback: _jpFontFallback,
                              ),
                              child: Text(
                                title,
                                maxLines: isSingleLineTitle ? 1 : 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ),
                        ),
                        SizedBox(width: columnGap),
                        Column(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: <Widget>[
                            Padding(
                              padding: EdgeInsets.only(
                                top: isVeryCompact ? 0 : 2,
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: <Widget>[
                                  _LedIndicatorDot(
                                    isLit: !isCompleted,
                                    color: accentColor,
                                  ),
                                  const SizedBox(width: 5),
                                  _LedIndicatorDot(
                                    isLit: !isCompleted,
                                    color: accentColor,
                                  ),
                                ],
                              ),
                            ),
                            Flexible(
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: Alignment.bottomRight,
                                child: AnimatedOpacity(
                                  duration: _pressAnimationDuration,
                                  opacity: isCompleted ? 1.0 : 0.0,
                                  child: Container(
                                    padding: badgePadding,
                                    decoration: BoxDecoration(
                                      color: const Color(0xFF141820),
                                      borderRadius: BorderRadius.circular(4),
                                      border: Border.all(
                                        color: const Color(0xFF2C3340),
                                        width: 1,
                                      ),
                                    ),
                                    child: Text(
                                      '完了',
                                      maxLines: 1,
                                      softWrap: false,
                                      style: TextStyle(
                                        color: const Color(0xFF7D889A),
                                        fontSize: badgeFontSize,
                                        fontWeight: FontWeight.w700,
                                        letterSpacing: 0.8,
                                        height: 1.1,
                                        fontFamilyFallback: _jpFontFallback,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 物理スイッチ右上に配置する極小LEDドットインジケーター。
class _LedIndicatorDot extends StatelessWidget {
  const _LedIndicatorDot({
    required this.isLit,
    required this.color,
  });

  final bool isLit;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      duration: TactileSwitch._pressAnimationDuration,
      width: 5.5,
      height: 5.5,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: isLit ? color : const Color(0xFF252930),
        boxShadow: isLit
            ? <BoxShadow>[
                BoxShadow(
                  color: color.withValues(alpha: 0.85),
                  blurRadius: 6,
                  spreadRadius: 1,
                ),
              ]
            : const <BoxShadow>[],
      ),
    );
  }
}
