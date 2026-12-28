import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/reset_settings.dart';
import '../models/todo_state.dart';

/// SharedPreferences による完全ローカル永続化サービス。
class StorageService {
  StorageService({this._preferences});

  static const String _todoStateKey = 'one_day_todo_state_v1';
  static const String _resetSettingsKey = 'one_day_todo_settings_v1';
  static const String _isAdRemovedKey = 'one_day_todo_is_ad_removed_v1';

  SharedPreferences? _preferences;

  Future<SharedPreferences> _getPrefs() async {
    return _preferences ??= await SharedPreferences.getInstance();
  }

  Future<TodoState> loadTodoState() async {
    try {
      final prefs = await _getPrefs();
      final rawJson = prefs.getString(_todoStateKey);
      if (rawJson == null || rawJson.isEmpty) {
        return TodoState.initial();
      }

      final decoded = jsonDecode(rawJson);
      if (decoded is Map<String, dynamic>) {
        return TodoState.fromJson(decoded);
      }
      if (decoded is Map) {
        return TodoState.fromJson(Map<String, dynamic>.from(decoded));
      }
    } catch (_) {
      // ストレージ初期化失敗・データ破損時は安全に初期状態へフォールバックする。
    }
    return TodoState.initial();
  }

  Future<void> saveTodoState(TodoState state) async {
    try {
      final prefs = await _getPrefs();
      final encoded = jsonEncode(state.toJson());
      await prefs.setString(_todoStateKey, encoded);
    } catch (_) {
      // 永続化失敗時もアプリ本体をクラッシュさせない。
    }
  }

  Future<ResetSettings> loadResetSettings() async {
    try {
      final prefs = await _getPrefs();
      final rawJson = prefs.getString(_resetSettingsKey);
      if (rawJson == null || rawJson.isEmpty) {
        return ResetSettings.defaults;
      }

      final decoded = jsonDecode(rawJson);
      if (decoded is Map<String, dynamic>) {
        return ResetSettings.fromJson(decoded);
      }
      if (decoded is Map) {
        return ResetSettings.fromJson(Map<String, dynamic>.from(decoded));
      }
    } catch (_) {
      // 未保存・データ破損時はデフォルト設定（24h・一括）へ安全にフォールバックする。
    }
    return ResetSettings.defaults;
  }

  Future<void> saveResetSettings(ResetSettings settings) async {
    try {
      final prefs = await _getPrefs();
      final encoded = jsonEncode(settings.toJson());
      await prefs.setString(_resetSettingsKey, encoded);
    } catch (_) {
      // 永続化失敗時もアプリ本体をクラッシュさせない。
    }
  }

  Future<bool> loadIsAdRemoved() async {
    try {
      final prefs = await _getPrefs();
      return prefs.getBool(_isAdRemovedKey) ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<void> saveIsAdRemoved(bool isRemoved) async {
    try {
      final prefs = await _getPrefs();
      await prefs.setBool(_isAdRemovedKey, isRemoved);
    } catch (_) {
      // 永続化失敗時もアプリ本体をクラッシュさせない。
    }
  }
}
