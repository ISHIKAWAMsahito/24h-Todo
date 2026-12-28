import 'package:characters/characters.dart';
import 'package:flutter/foundation.dart';

import 'reset_settings.dart';

/// 1日だけのTodoにおける単一スロットの状態。
@immutable
class TodoSlot {
  const TodoSlot({
    this.title,
    this.isCompleted = false,
    this.createdAt,
  });

  const TodoSlot.empty()
      : title = null,
        isCompleted = false,
        createdAt = null;

  final String? title;
  final bool isCompleted;
  final DateTime? createdAt;

  bool get isEmpty => title == null || title!.trim().isEmpty;
  bool get isOccupied => !isEmpty;

  TodoSlot copyWith({
    String? title,
    bool clearTitle = false,
    bool? isCompleted,
    DateTime? createdAt,
    bool clearCreatedAt = false,
  }) {
    return TodoSlot(
      title: clearTitle ? null : (title ?? this.title),
      isCompleted: isCompleted ?? this.isCompleted,
      createdAt: clearCreatedAt ? null : (createdAt ?? this.createdAt),
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'title': title,
      'isCompleted': isCompleted,
      'createdAtMs': createdAt?.millisecondsSinceEpoch,
    };
  }

  factory TodoSlot.fromJson(Map<String, dynamic> json) {
    final rawTitle = json['title'];
    final normalizedTitle =
        rawTitle is String ? TodoState.sanitizeTitle(rawTitle) : null;
    if (normalizedTitle == null) {
      return const TodoSlot.empty();
    }
    final rawCreatedAtMs = json['createdAtMs'];
    final DateTime? parsedCreatedAt = rawCreatedAtMs is int
        ? DateTime.fromMillisecondsSinceEpoch(rawCreatedAtMs)
        : null;
    return TodoSlot(
      title: normalizedTitle,
      isCompleted: json['isCompleted'] == true,
      createdAt: parsedCreatedAt,
    );
  }
}

/// 固定5スロットとリセットサイクルの開始時刻を保持するアプリ状態。
@immutable
class TodoState {
  const TodoState({
    required this.slots,
    required this.startedAt,
  }) : assert(slots.length == slotCount);

  static const int slotCount = 5;
  static const int maxTitleLength = 40;
  static const Duration cycleDuration = Duration(hours: 24);
  static const Duration warningThreshold = Duration(hours: 3);

  final List<TodoSlot> slots;
  final DateTime? startedAt;

  factory TodoState.initial() {
    return TodoState(
      slots: List<TodoSlot>.unmodifiable(
        List<TodoSlot>.generate(slotCount, (_) => const TodoSlot.empty()),
      ),
      startedAt: null,
    );
  }

  bool get hasAnyTask => slots.any((slot) => slot.isOccupied);
  int get occupiedCount => slots.where((slot) => slot.isOccupied).length;

  /// まだタスクが1つもなく、カウントダウン待機中かどうか。
  bool get isWaiting =>
      !hasAnyTask || (startedAt == null && _earliestCreatedAt(slots) == null);

  static DateTime? _earliestCreatedAt(
    List<TodoSlot> slots, {
    DateTime? fallback,
  }) {
    DateTime? earliest;
    for (final slot in slots) {
      if (!slot.isOccupied) {
        continue;
      }
      final start = slot.createdAt ?? fallback;
      if (start == null) {
        continue;
      }
      if (earliest == null || start.isBefore(earliest)) {
        earliest = start;
      }
    }
    return earliest;
  }

  DateTime? _effectiveStartForSlot(TodoSlot slot, ResetSettings settings) {
    if (!slot.isOccupied) {
      return null;
    }
    if (settings.isIndividual) {
      return slot.createdAt ?? startedAt;
    }
    return startedAt ?? slot.createdAt;
  }

  Duration _remainingFromStart(
    DateTime? start,
    DateTime now,
    ResetSettings settings,
  ) {
    if (start == null) {
      return settings.cycleDuration;
    }
    final elapsed = now.difference(start);
    if (elapsed.isNegative) {
      return settings.cycleDuration;
    }
    final remaining = settings.cycleDuration - elapsed;
    return remaining.isNegative ? Duration.zero : remaining;
  }

  /// 指定スロット単体の残り時間を返す。空きスロットの場合は null。
  Duration? remainingForSlotAt(
    int index,
    DateTime now, {
    ResetSettings settings = ResetSettings.defaults,
  }) {
    if (index < 0 || index >= slotCount) {
      return null;
    }
    final slot = slots[index];
    if (slot.isEmpty) {
      return null;
    }
    final start = _effectiveStartForSlot(slot, settings);
    return _remainingFromStart(start, now, settings);
  }

  /// 指定スロット単体が警告状態（残り時間が閾値未満）かどうか。
  bool isSlotWarningAt(
    int index,
    DateTime now, {
    ResetSettings settings = ResetSettings.defaults,
  }) {
    final remaining = remainingForSlotAt(index, now, settings: settings);
    if (remaining == null) {
      return false;
    }
    return remaining < settings.warningThreshold;
  }

  /// 指定時刻における画面上部基準の残り時間を返す。
  /// 待機中は設定されたサイクル時間、個別モード時は最短期限タスクの残り時間を返す。
  Duration remainingAt(
    DateTime now, {
    ResetSettings settings = ResetSettings.defaults,
  }) {
    if (isWaiting) {
      return settings.cycleDuration;
    }
    if (settings.isBatch) {
      final start = startedAt ?? _earliestCreatedAt(slots);
      return _remainingFromStart(start, now, settings);
    }

    Duration? shortest;
    for (int i = 0; i < slotCount; i++) {
      final slotRemaining = remainingForSlotAt(i, now, settings: settings);
      if (slotRemaining == null) {
        continue;
      }
      if (shortest == null || slotRemaining < shortest) {
        shortest = slotRemaining;
      }
    }
    return shortest ?? settings.cycleDuration;
  }

  /// 指定時刻で期限切れのタスクが存在するかどうか。
  bool isExpiredAt(
    DateTime now, {
    ResetSettings settings = ResetSettings.defaults,
  }) {
    if (settings.isBatch) {
      final start = startedAt;
      if (start == null) {
        return false;
      }
      return now.difference(start) >= settings.cycleDuration;
    }

    for (final slot in slots) {
      if (!slot.isOccupied) {
        continue;
      }
      final start = slot.createdAt ?? startedAt;
      if (start != null && now.difference(start) >= settings.cycleDuration) {
        return true;
      }
    }
    return false;
  }

  /// 残り時間の割合（0.0 〜 1.0）。待機中は 1.0。
  double progressAt(
    DateTime now, {
    ResetSettings settings = ResetSettings.defaults,
  }) {
    if (isWaiting) {
      return 1.0;
    }
    final remainingMs = remainingAt(now, settings: settings).inMilliseconds;
    return (remainingMs / settings.cycleDuration.inMilliseconds)
        .clamp(0.0, 1.0);
  }

  /// 残り時間が警告閾値未満かどうか。
  bool isWarningAt(
    DateTime now, {
    ResetSettings settings = ResetSettings.defaults,
  }) {
    if (isWaiting) {
      return false;
    }
    return remainingAt(now, settings: settings) < settings.warningThreshold;
  }

  /// 空きスロットへ新規タスクを登録する。
  /// モードにかかわらず各スロットの [TodoSlot.createdAt] に登録時刻を記録し、
  /// 全スロットが空の状態からの初回登録時のみ [startedAt] を開始する。
  TodoState registerTask(int index, String rawTitle, DateTime now) {
    if (index < 0 || index >= slotCount) {
      return this;
    }
    final sanitized = sanitizeTitle(rawTitle);
    if (sanitized == null) {
      return this;
    }

    final updatedSlots = List<TodoSlot>.from(slots);
    updatedSlots[index] = TodoSlot(
      title: sanitized,
      isCompleted: false,
      createdAt: now,
    );

    return TodoState(
      slots: List<TodoSlot>.unmodifiable(updatedSlots),
      startedAt: startedAt ?? now,
    );
  }

  /// 登録済みスロットの完了／未完了を切り替える。
  TodoState toggleCompleted(int index) {
    if (index < 0 || index >= slotCount) {
      return this;
    }
    final target = slots[index];
    if (target.isEmpty) {
      return this;
    }

    final updatedSlots = List<TodoSlot>.from(slots);
    updatedSlots[index] = target.copyWith(isCompleted: !target.isCompleted);

    return TodoState(
      slots: List<TodoSlot>.unmodifiable(updatedSlots),
      startedAt: startedAt,
    );
  }

  /// 登録済みスロットのタイトルを更新する。空白のみの場合は削除扱いとする。
  TodoState updateTask(
    int index,
    String rawTitle, {
    ResetSettings settings = ResetSettings.defaults,
  }) {
    if (index < 0 || index >= slotCount) {
      return this;
    }
    final target = slots[index];
    if (target.isEmpty) {
      return this;
    }

    final sanitized = sanitizeTitle(rawTitle);
    if (sanitized == null) {
      return deleteTask(index, settings: settings);
    }

    final updatedSlots = List<TodoSlot>.from(slots);
    updatedSlots[index] = target.copyWith(title: sanitized);

    return TodoState(
      slots: List<TodoSlot>.unmodifiable(updatedSlots),
      startedAt: startedAt,
    );
  }

  /// 指定スロットを削除する。
  /// 全スロットが空になった場合は [startedAt] もリセットする。
  /// 個別モード時に残存タスクがある場合は、残存スロットの最古 [TodoSlot.createdAt] へ [startedAt] を同期する。
  TodoState deleteTask(
    int index, {
    ResetSettings settings = ResetSettings.defaults,
  }) {
    if (index < 0 || index >= slotCount) {
      return this;
    }
    if (slots[index].isEmpty) {
      return this;
    }

    final updatedSlots = List<TodoSlot>.from(slots);
    updatedSlots[index] = const TodoSlot.empty();
    final stillHasTasks = updatedSlots.any((slot) => slot.isOccupied);

    if (!stillHasTasks) {
      return TodoState(
        slots: List<TodoSlot>.unmodifiable(updatedSlots),
        startedAt: null,
      );
    }

    final nextStartedAt = settings.isIndividual
        ? _earliestCreatedAt(updatedSlots, fallback: startedAt)
        : startedAt;

    return TodoState(
      slots: List<TodoSlot>.unmodifiable(updatedSlots),
      startedAt: nextStartedAt,
    );
  }

  /// 残存スロットの最古 [TodoSlot.createdAt] へ [startedAt] を同期する。
  /// 個別モードから一括モードへ切り替える際の不自然なタイマー遡りを防止する。
  TodoState synchronizeStartedAt() {
    if (!hasAnyTask) {
      return startedAt == null ? this : TodoState.initial();
    }
    final syncedStart = _earliestCreatedAt(slots, fallback: startedAt);
    if (syncedStart == startedAt) {
      return this;
    }
    return TodoState(
      slots: slots,
      startedAt: syncedStart,
    );
  }

  /// 期限切れのタスクをリセットする。
  /// 状態に変化がない場合は必ず `this` を返す（`identical()` 判定の契約を維持）。
  TodoState resetIfExpired(
    DateTime now, {
    ResetSettings settings = ResetSettings.defaults,
  }) {
    if (!hasAnyTask) {
      return startedAt != null ? TodoState.initial() : this;
    }

    if (settings.isBatch) {
      if (isExpiredAt(now, settings: settings)) {
        return TodoState.initial();
      }
      return this;
    }

    var changed = false;
    final updatedSlots = List<TodoSlot>.from(slots);
    for (int i = 0; i < slotCount; i++) {
      final slot = updatedSlots[i];
      if (!slot.isOccupied) {
        continue;
      }
      final start = slot.createdAt ?? startedAt;
      if (start != null && now.difference(start) >= settings.cycleDuration) {
        updatedSlots[i] = const TodoSlot.empty();
        changed = true;
      }
    }

    if (!changed) {
      return this;
    }

    final stillHasTasks = updatedSlots.any((slot) => slot.isOccupied);
    if (!stillHasTasks) {
      return TodoState.initial();
    }

    final nextStartedAt = _earliestCreatedAt(updatedSlots, fallback: startedAt);
    return TodoState(
      slots: List<TodoSlot>.unmodifiable(updatedSlots),
      startedAt: nextStartedAt,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'startedAtMs': startedAt?.millisecondsSinceEpoch,
      'slots': slots.map((slot) => slot.toJson()).toList(growable: false),
    };
  }

  factory TodoState.fromJson(Map<String, dynamic> json) {
    final rawSlots = json['slots'];
    final parsedSlots = List<TodoSlot>.generate(slotCount, (index) {
      if (rawSlots is List && index < rawSlots.length) {
        final item = rawSlots[index];
        if (item is Map<String, dynamic>) {
          return TodoSlot.fromJson(item);
        }
        if (item is Map) {
          return TodoSlot.fromJson(Map<String, dynamic>.from(item));
        }
      }
      return const TodoSlot.empty();
    });

    final hasTask = parsedSlots.any((slot) => slot.isOccupied);
    final rawStartedAtMs = json['startedAtMs'];
    final DateTime? rawStartedAt = hasTask && rawStartedAtMs is int
        ? DateTime.fromMillisecondsSinceEpoch(rawStartedAtMs)
        : null;
    final DateTime? parsedStartedAt =
        hasTask ? (rawStartedAt ?? _earliestCreatedAt(parsedSlots)) : null;

    // 後方互換マイグレーション：旧形式データで createdAt が未保存のタスクへ startedAt を補完する。
    final migratedSlots = parsedSlots.map((slot) {
      if (slot.isOccupied &&
          slot.createdAt == null &&
          parsedStartedAt != null) {
        return slot.copyWith(createdAt: parsedStartedAt);
      }
      return slot;
    }).toList(growable: false);

    return TodoState(
      slots: List<TodoSlot>.unmodifiable(migratedSlots),
      startedAt: parsedStartedAt,
    );
  }

  static String? sanitizeTitle(String rawTitle) {
    final trimmed = rawTitle.trim();
    if (trimmed.isEmpty) {
      return null;
    }
    final chars = trimmed.characters;
    if (chars.length > maxTitleLength) {
      return chars.take(maxTitleLength).toString();
    }
    return trimmed;
  }
}
