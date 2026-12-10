import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunes404/player/player_controller.dart';
import 'package:tunes404/ui/widgets.dart';

void main() {
  test('the slider leaves room at the quiet end and keeps both ends', () {
    expect(PlayerController.gainForLevel(0), 0);
    expect(PlayerController.gainForLevel(1), 1);
    expect(PlayerController.gainForLevel(0.5), 0.25);
    expect(PlayerController.gainForLevel(0.1), closeTo(0.01, 1e-9));
    expect(PlayerController.gainForLevel(2), 1);
  });

  testWidgets('volume slider fits a narrow phone in the mini player height and reports changes', (tester) async {
    double? got;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(width: 300, height: 32, child: VolumeSlider(level: 0.3, onChanged: (v) => got = v)),
        ),
      ),
    ));
    expect(find.text('30%'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.byType(Slider));
    expect(got, closeTo(0.5, 0.05));
  });
}
