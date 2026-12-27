import 'dart:async';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/models/ai_provider.dart';
import 'package:anx_reader/providers/ai_providers.dart';
import 'package:anx_reader/service/ai/custom_ai_keys.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../ai_delivery_test.dart' show alice, bob;
import '../vault_session_test.dart' show TestStore;

class _ControlledWrites extends Fake implements SharedPreferences {
  _ControlledWrites(this.storage, {this.reject, this.gate});

  final SharedPreferences storage;
  final String? reject;
  final Completer<void>? gate;
  final writes = <String>[];

  @override
  String? getString(String key) => storage.getString(key);

  @override
  Future<bool> setString(String key, String value) async {
    writes.add(key);
    if (key == reject) return false;
    final result = await storage.setString(key, value);
    if (key == 'aiProviders') await gate?.future;
    return result;
  }

  @override
  Future<void> reload() => storage.reload();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final prefs = Prefs();
  late ProviderContainer container;
  late AiProviders registry;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await prefs.initPrefs();
    prefs.saveAiProviders([alice, bob]);
    prefs.selectedAiService = alice.id;
    container = ProviderContainer();
    addTearDown(container.dispose);
    registry = container.read(aiProvidersProvider.notifier);
  });

  test('switching providers and saving a new model preserves keys, other profiles and the independent image choice', () async {
    await registry.setDefaultImageModel((account: alice, model: 'paint'));
    await prefs.saveChatTools(bob, ['calculator']);
    final edit = registry.editDefault(forImage: false);
    expect(edit.initialModel(bob), bob.model);
    expect(await edit.save((account: bob, model: '  named-model  ')), isTrue);
    final selected = registry.getSelectedProvider()!;
    expect(selected.id, bob.id);
    expect(selected.model, 'named-model');
    expect(selected.currentApiKey, bob.currentApiKey);
    expect(prefs.approvedChatTools(selected), isEmpty);
    expect(registry.getProviderById(alice.id), alice);
    expect(registry.getDefaultImageModel(), (account: alice, model: 'paint'));
    await prefs.prefs.reload();
    registry.refresh();
    expect(registry.getSelectedProvider()?.model, 'named-model');
    expect(registry.getDefaultImageModel()?.model, 'paint');
    expect(await edit.save((account: alice, model: 'outdated')), isFalse);
  });

  test('custom keys stay device-only and a model selection does not rewrite the credential store', () async {
    final previous = CustomAiKeys.device;
    final store = TestStore();
    CustomAiKeys.device = CustomAiKeys(store);
    addTearDown(() => CustomAiKeys.device = previous);
    final custom = alice.copyWith(
      id: '${customAiPrefix}gateway',
      apiKeys: [const AiApiKey(id: 'fixture', key: 'only-in-device-store')],
    );
    await registry.saveCustom(custom);
    final account = registry.getProviderById(custom.id)!;
    final writes = store.writes;
    expect(
      await registry.editDefault(forImage: false).save((
        account: account,
        model: 'user-specified',
      )),
      isTrue,
    );
    expect(store.writes, writes);
    expect(
      prefs.prefs.getString('aiProviders'),
      isNot(contains('only-in-device-store')),
    );
    registry.refresh();
    expect(
      registry.getSelectedProvider()?.currentApiKey,
      'only-in-device-store',
    );
    expect(registry.getSelectedProvider()?.model, 'user-specified');
  });

  for (final reject in ['aiProviders', 'selectedAiService']) {
    test(
      'a failed $reject write leaves the old account and model selected',
      () async {
        final storage = prefs.prefs;
        final writes = _ControlledWrites(storage, reject: reject);
        final edit = registry.editDefault(forImage: false);
        prefs.prefs = writes;
        addTearDown(() => prefs.prefs = storage);
        expect(await edit.save((account: bob, model: 'not-saved')), isFalse);
        expect(registry.getSelectedProvider(), alice);
        expect(registry.getProviderById(bob.id), bob);
        if (reject == 'aiProviders') expect(writes.writes, ['aiProviders']);
        prefs.prefs = storage;
        await storage.reload();
        registry.refresh();
        expect(registry.getSelectedProvider(), alice);
        expect(registry.getProviderById(bob.id), bob);
      },
    );
  }

  test(
    'a newer provider edit wins while the previous selection is being written',
    () async {
      final storage = prefs.prefs;
      final gate = Completer<void>();
      final writes = _ControlledWrites(storage, gate: gate);
      final edit = registry.editDefault(forImage: false);
      prefs.prefs = writes;
      addTearDown(() => prefs.prefs = storage);
      final pending = edit.save((account: bob, model: 'obsolete'));
      expect(writes.writes, ['aiProviders']);
      registry.updateProvider(bob.copyWith(model: 'newer'));
      gate.complete();
      expect(await pending, isFalse);
      prefs.prefs = storage;
      await storage.reload();
      registry.refresh();
      expect(registry.getSelectedProvider(), alice);
      expect(registry.getProviderById(bob.id)?.model, 'newer');
    },
  );

  test('image drafts start empty for other providers and cannot replace newer defaults', () async {
    await registry.setDefaultImageModel((
      account: alice,
      model: 'previous-image',
    ));
    final edit = registry.editDefault(forImage: true);
    expect(edit.initialModel(alice), 'previous-image');
    expect(edit.initialModel(bob), isEmpty);
    await registry.setDefaultImageModel((account: bob, model: 'new-image'));
    expect(await edit.save((account: alice, model: 'stale-image')), isFalse);
    expect(registry.getDefaultImageModel()?.model, 'new-image');
    expect(registry.getSelectedProvider(), alice);
  });

  test(
    'ambiguous, disabled and edited profiles cannot receive a stale choice',
    () async {
      final old = registry.editDefault(forImage: false);
      registry.updateProvider(bob.copyWith(url: 'https://changed.invalid/v1'));
      expect(old.isCurrent(bob), isFalse);
      expect(await old.save((account: bob, model: 'obsolete')), isFalse);
      prefs.saveAiProviders([
        alice,
        alice.copyWith(title: 'duplicate'),
        bob.copyWith(enabled: false),
      ]);
      registry.refresh();
      final edit = registry.editDefault(forImage: false);
      expect(edit.providers, isEmpty);
      expect(registry.getSelectedProvider(), isNull);
      expect(await edit.save((account: alice, model: 'fallback')), isFalse);
    },
  );
}
