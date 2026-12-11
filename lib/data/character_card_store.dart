// 角色卡存储 —— 照一代 CharacterCard.kt / Operit2 角色卡系统。
// 角色卡 = 给 AI 套一个固定人设/设定，选中后注入 system prompt。
// 存 SharedPreferences JSON（跨会话/重启保留），纯 Dart 六端通吃。
library;

import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';

class CharacterCard {
  const CharacterCard({
    required this.id,
    required this.name,
    this.description = '',
    this.personality = '',
    this.prompt = '',
    this.avatarPath = '',
    this.isDefault = false,
  });

  final String id;
  final String name;
  final String description;
  final String personality;
  final String prompt;
  final String avatarPath;
  final bool isDefault;

  /// 注入 system prompt 的完整人设文本。
  String get systemPromptText {
    final parts = <String>[
      if (prompt.trim().isNotEmpty) prompt.trim(),
      if (description.trim().isNotEmpty) '设定：${description.trim()}',
      if (personality.trim().isNotEmpty) '性格：${personality.trim()}',
    ];
    if (parts.isEmpty) return '';
    return '<assistant_role source="character_card">\n${parts.join('\n')}\n</assistant_role>';
  }

  Map<String, dynamic> toJson() => {
        'id': id, 'name': name, 'description': description,
        'personality': personality, 'prompt': prompt,
        'avatarPath': avatarPath, 'isDefault': isDefault,
      };

  static CharacterCard fromJson(Map m) => CharacterCard(
        id: '${m['id'] ?? ''}',
        name: '${m['name'] ?? ''}',
        description: '${m['description'] ?? ''}',
        personality: '${m['personality'] ?? ''}',
        prompt: '${m['prompt'] ?? ''}',
        avatarPath: '${m['avatarPath'] ?? ''}',
        isDefault: m['isDefault'] == true,
      );
}

class CharacterCardStore {
  CharacterCardStore._();
  static final CharacterCardStore instance = CharacterCardStore._();

  static const _kCards = 'character_cards_v1';
  static const _kActive = 'character_card_active_v1';

  Future<SharedPreferences> get _prefs => SharedPreferences.getInstance();

  Future<List<CharacterCard>> load() async {
    final raw = (await _prefs).getString(_kCards);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final d = jsonDecode(raw);
      if (d is! List) return const [];
      return d.whereType<Map>()
          .map((e) => CharacterCard.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    } catch (_) {
      return const [];
    }
  }

  Future<void> _save(List<CharacterCard> cards) async {
    await (await _prefs).setString(
        _kCards, jsonEncode(cards.map((c) => c.toJson()).toList()));
  }

  Future<String?> activeId() async => (await _prefs).getString(_kActive);

  /// 当前激活角色卡（null = 无角色）。
  Future<CharacterCard?> active() async {
    final id = await activeId();
    if (id == null || id.isEmpty) return null;
    for (final c in await load()) {
      if (c.id == id) return c;
    }
    return null;
  }

  Future<void> setActive(String? id) async {
    final sp = await _prefs;
    if (id == null || id.isEmpty) {
      await sp.remove(_kActive);
    } else {
      await sp.setString(_kActive, id);
    }
  }

  Future<CharacterCard> upsert(CharacterCard card) async {
    final list = (await load()).where((c) => c.id != card.id).toList();
    list.add(card);
    await _save(list);
    return card;
  }

  Future<void> remove(String id) async {
    await _save((await load()).where((c) => c.id != id).toList());
    if (await activeId() == id) await setActive(null);
  }

  String newId() => 'card-${DateTime.now().microsecondsSinceEpoch}';
}