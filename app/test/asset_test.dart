import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('web client asset is bundled', () async {
    final data = await rootBundle.load('assets/web/index.html');
    expect(data.lengthInBytes, greaterThan(1000));
  });
}
