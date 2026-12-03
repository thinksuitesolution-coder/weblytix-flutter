import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:weblytix_flutter/weblytix_flutter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final sent = <Map<String, dynamic>>[];
  final replies = <(int, Map<String, dynamic>?)>[];

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    PackageInfo.setMockInitialValues(appName: 'Shop', packageName: 'com.test.flutter', version: '1.2.3', buildNumber: '7', buildSignature: '', installerStore: null);
    Weblytix.debugSetSender((url, body) async {
      sent.add(jsonDecode(body) as Map<String, dynamic>);
      return replies.isNotEmpty ? replies.removeAt(0) : (200, <String, dynamic>{'ok': true});
    });
    Weblytix.track('before_init');
    // Tests run on the host OS, so pass the key directly.
    await Weblytix.init(key: 'wxa_flutterTestKey01', debug: true);
  });

  test('sends one ordered batch with the user, screen, value and items', () async {
    Weblytix.identify('u_flutter', {'plan': 'gold'});
    Weblytix.track('Bad Name!');
    Weblytix.track('123');
    Weblytix.screen('Cart');
    Weblytix.track('order_completed', props: {'order_id': 'A1', 'items': [{'product_id': 'SKU1', 'quantity': 2}]}, value: 1499);
    Weblytix.flush();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(sent, hasLength(1));
    final b = sent.single;
    expect(b['k'], 'wxa_flutterTestKey01');
    expect(b['b'], 'com.test.flutter');
    expect(b['sdk'], startsWith('flutter/'));
    expect((b['d'] as Map)['app'], '1.2.3');
    final names = (b['e'] as List).map((e) => e['n']).toList();
    expect(names.take(2), ['session_start', 'first_open']);
    for (final n in ['before_init', 'app_open', 'identify', 'bad_name_', 'screen_view', 'order_completed']) {
      expect(names, contains(n));
    }
    expect(names, isNot(contains('123')));
    final order = (b['e'] as List).firstWhere((e) => e['n'] == 'order_completed');
    expect(order['u'], 'u_flutter');
    expect(order['sc'], 'Cart');
    expect(order['v'], 1499);
    expect(order['p']['items'], [{'product_id': 'SKU1', 'quantity': 2}]);
    expect(Weblytix.debugState()['queue'], 0);
    await Future<void>.delayed(const Duration(milliseconds: 400)); // saves are batched every 250 ms
    final saved = jsonDecode((await SharedPreferences.getInstance()).getString('weblytix_sdk') ?? '{}');
    expect(saved['install'], Weblytix.debugState()['install']);
  });

  test('keeps events on errors, drops a rejected batch, pauses on the kill switch', () async {
    replies.addAll([(503, null), (400, {'error': 'bad_batch'}), (200, {'off': true, 'retryAfter': 60})]);
    Weblytix.track('a');
    Weblytix.flush();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(Weblytix.debugState()['queue'], greaterThan(0));
    Weblytix.flush();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(Weblytix.debugState()['queue'], 0);
    Weblytix.track('b');
    Weblytix.flush();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(Weblytix.debugState()['pausedUntil'] as int, greaterThan(DateTime.now().millisecondsSinceEpoch));
    Weblytix.track('c');
    expect(Weblytix.debugState()['queue'], 0);
  });

  test('reset gives a new device id and never throws on odd input', () async {
    final before = Weblytix.debugState()['install'];
    Weblytix.reset();
    expect(Weblytix.debugState()['install'], isNot(before));
    expect(Weblytix.debugState()['user'], isNull);
    expect(() { Weblytix.track(''); Weblytix.identify(''); Weblytix.screen(''); Weblytix.track('x', props: {'o': Object(), 'n': null}); }, returnsNormally);
  });
}
