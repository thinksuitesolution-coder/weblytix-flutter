import 'package:flutter/material.dart';
import 'package:weblytix_flutter/weblytix_flutter.dart';

// Run against a local Weblytix: flutter run --dart-define=WX_KEY=wxa_… --dart-define=WX_ENDPOINT=http://10.0.2.2:3000/api/app/collect
const key = String.fromEnvironment('WX_KEY', defaultValue: 'wxa_replace_me_000');
const endpoint = String.fromEnvironment('WX_ENDPOINT', defaultValue: 'https://weblytix.in/api/app/collect');

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Weblytix.init(androidKey: key, iosKey: key, endpoint: endpoint, debug: true);
  runApp(MaterialApp(navigatorObservers: [WeblytixObserver()], initialRoute: 'Home', routes: {
    'Home': (_) => const Home(),
    'Checkout': (_) => const Checkout(),
  }));
}

class Home extends StatefulWidget {
  const Home({super.key});
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  @override
  void initState() {
    super.initState();
    Weblytix.track('promotion_clicked', props: {'promo_id': 'diwali', 'promo_name': 'Diwali 20% off'});
    Weblytix.identify('u_flutter_1', {'plan': 'gold'});
    Weblytix.track('product_added', props: {'product_id': 'SKU1', 'name': 'Red Shoes', 'price': 1499, 'quantity': 1}, value: 1499);
    Future.delayed(const Duration(seconds: 1), () { if (mounted) Navigator.of(context).pushNamed('Checkout'); });
  }

  @override
  Widget build(BuildContext context) => const Scaffold(body: Center(child: Text('Weblytix Flutter example')));
}

class Checkout extends StatelessWidget {
  const Checkout({super.key});
  @override
  Widget build(BuildContext context) => Scaffold(
        body: Center(
          child: ElevatedButton(
            onPressed: () {
              Weblytix.track('order_completed', props: {'order_id': 'ORD-F1', 'items': [{'product_id': 'SKU1', 'name': 'Red Shoes', 'price': 1499, 'quantity': 1}]}, value: 1499);
              Weblytix.flush();
            },
            child: const Text('Place order'),
          ),
        ),
      );
}
