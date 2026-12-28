import 'package:flutter/foundation.dart';

/// タスク自動リセットまでの経過時間オプション。
enum ResetInterval {
  hours24,
  hours12;

  int get hours => switch (this) {
        ResetInterval.hours24 => 24,
        ResetInterval.hours12 => 12,
      };

  Duration get cycleDuration => Duration(hours: hours);

  /// 残り時間の12.5%未満を警告閾値とする（24h -> 3時間、12h -> 1時間30分）。
  Duration get warningThreshold => switch (this) {
        ResetInterval.hours24 => const Duration(hours: 3),
        ResetInterval.hours12 => const Duration(minutes: 90),
      };

  String get storageValue => switch (this) {
        ResetInterval.hours24 => '24h',
        ResetInterval.hours12 => '12h',
      };

  static ResetInterval fromStorageValue(Object? raw) {
    if (raw == '12h') {
      return ResetInterval.hours12;
    }
    return ResetInterval.hours24;
  }
}

/// リセット判定の単位オプション。
enum ResetUnit {
  /// 1件目のタスク登録から設定時間後に全タスクを一括リセットする。
  batch,

  /// 各タスク登録から設定時間後にスロット単位で個別リセットする。
  individual;

  String get storageValue => switch (this) {
        ResetUnit.batch => 'batch',
        ResetUnit.individual => 'individual',
      };

  static ResetUnit fromStorageValue(Object? raw) {
    if (raw == 'individual') {
      return ResetUnit.individual;
    }
    return ResetUnit.batch;
  }
}

/// リセット間隔・リセット単位を保持する不変設定モデル。
@immutable
class ResetSettings {
  const ResetSettings({
    this.interval = ResetInterval.hours24,
    this.unit = ResetUnit.batch,
  });

  static const ResetSettings defaults = ResetSettings();

  final ResetInterval interval;
  final ResetUnit unit;

  int get hours => interval.hours;
  Duration get cycleDuration => interval.cycleDuration;
  Duration get warningThreshold => interval.warningThreshold;
  bool get isBatch => unit == ResetUnit.batch;
  bool get isIndividual => unit == ResetUnit.individual;

  ResetSettings copyWith({
    ResetInterval? interval,
    ResetUnit? unit,
  }) {
    return ResetSettings(
      interval: interval ?? this.interval,
      unit: unit ?? this.unit,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'interval': interval.storageValue,
      'unit': unit.storageValue,
    };
  }

  factory ResetSettings.fromJson(Map<String, dynamic> json) {
    return ResetSettings(
      interval: ResetInterval.fromStorageValue(json['interval']),
      unit: ResetUnit.fromStorageValue(json['unit']),
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    return other is ResetSettings &&
        other.interval == interval &&
        other.unit == unit;
  }

  @override
  int get hashCode => Object.hash(interval, unit);
}
