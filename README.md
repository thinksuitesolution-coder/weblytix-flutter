# Weblytix for Flutter

App analytics for [Weblytix](https://weblytix.in): users, screens, sales, offers and each logged-in user's activity.
Android and iOS.

```yaml
# pubspec.yaml
dependencies:
  weblytix_flutter:
    git:
      url: https://github.com/thinksuitesolution-coder/weblytix-flutter
      ref: 1.0.0
```

```dart
import 'package:weblytix_flutter/weblytix_flutter.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Weblytix.init(androidKey: 'wxa_…', iosKey: 'wxa_…');   // keys: Weblytix → Mobile App → Apps & install
  runApp(MaterialApp(navigatorObservers: [WeblytixObserver()], home: const Home()));
}

Weblytix.identify(user.id, {'plan': 'gold'});   // after login: your internal id, never email or phone
Weblytix.track('order_completed', props: {'order_id': 'A1'}, value: 1499);
Weblytix.screen('Checkout');                     // routes without a name
Weblytix.reset();                                // on logout
```

Automatic: installs, app opens, sessions, app updates, named-route screens, uncaught errors.
Safety: nothing throws or blocks the UI; events wait in a small saved queue (max 1,000) and go in batches.
