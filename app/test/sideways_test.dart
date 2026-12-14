// The player's own full screen where a browser has none (Safari on an iPhone): the app drawn a
// quarter turn clockwise while the phone is upright, nothing lost on the way in or out.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iptv_player/desktop_window.dart';
import 'package:iptv_player/ui/sideways.dart';

/// Counts its taps, to tell a screen kept from one built anew, and shows the size it is told.
class _Screen extends StatefulWidget {
  const _Screen();

  @override
  State<_Screen> createState() => _ScreenState();
}

class _ScreenState extends State<_Screen> {
  var taps = 0;

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    return Scaffold(
      body: Center(
        child: TextButton(
          onPressed: () => setState(() => taps++),
          child: Text('$taps taps, ${size.width.round()}x${size.height.round()}'),
        ),
      ),
    );
  }
}

Future<void> _pump(WidgetTester tester, Size screen, {bool always = false}) async {
  tester.view.physicalSize = screen;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      builder: (_, child) => Sideways(always: always, child: child!),
      home: const _Screen(),
    ),
  );
}

int _turns(WidgetTester tester) => tester
    .widget<RotatedBox>(find.descendant(of: find.byType(Sideways), matching: find.byType(RotatedBox)))
    .quarterTurns;

void main() {
  final own = DesktopWindow.instance.ownFullScreen;
  tearDown(() => own.value = false);

  test('turned a quarter clockwise: the size the other way round, each inset on the side it ends up', () {
    const upright = MediaQueryData(
      size: Size(390, 844),
      // The notch above, the home bar below
      padding: EdgeInsets.fromLTRB(0, 47, 0, 34),
      viewPadding: EdgeInsets.fromLTRB(0, 47, 0, 34),
    );
    final turned = Sideways.turned(upright);
    expect(turned.size, const Size(844, 390));
    // The phone's top (the notch) is the app's left, its bottom (the home bar) the app's right
    expect(turned.padding, const EdgeInsets.fromLTRB(47, 0, 34, 0));
    expect(turned.viewPadding, const EdgeInsets.fromLTRB(47, 0, 34, 0));
  });

  testWidgets('a phone upright: the app turns for its own full screen and back, the screen kept', (tester) async {
    await _pump(tester, const Size(390, 844));
    expect(_turns(tester), 0);
    await tester.tap(find.byType(TextButton));
    await tester.pump();
    expect(find.text('1 taps, 390x844'), findsOneWidget);

    own.value = true;
    await tester.pump();
    expect(_turns(tester), 1);
    // Laid out landscape, the same screen with its state, and a tap still lands on its button
    expect(find.text('1 taps, 844x390'), findsOneWidget);
    expect(tester.getSize(find.byType(_Screen)), const Size(844, 390));
    await tester.tap(find.byType(TextButton));
    await tester.pump();
    expect(find.text('2 taps, 844x390'), findsOneWidget);

    own.value = false;
    await tester.pump();
    expect(_turns(tester), 0);
    expect(find.text('2 taps, 390x844'), findsOneWidget);
  });

  testWidgets('a phone on its side is landscape already: nothing to turn', (tester) async {
    await _pump(tester, const Size(844, 390));
    own.value = true;
    await tester.pump();
    expect(_turns(tester), 0);
    expect(find.text('0 taps, 844x390'), findsOneWidget);
  });

  testWidgets('turned upright again in full screen, the app turns again', (tester) async {
    await _pump(tester, const Size(844, 390));
    own.value = true;
    await tester.pump();
    expect(_turns(tester), 0);
    tester.view.physicalSize = const Size(390, 844);
    await tester.pump();
    expect(_turns(tester), 1);
    expect(find.text('0 taps, 844x390'), findsOneWidget);
  });

  testWidgets('opened from the Home Screen, upright: always turned, as the native apps', (tester) async {
    await _pump(tester, const Size(390, 844), always: true);
    expect(_turns(tester), 1);
    expect(find.text('0 taps, 844x390'), findsOneWidget);
    await tester.tap(find.byType(TextButton));
    await tester.pump();
    expect(find.text('1 taps, 844x390'), findsOneWidget);
  });

  testWidgets('opened from the Home Screen, on its side: landscape already, nothing to turn', (tester) async {
    await _pump(tester, const Size(844, 390), always: true);
    expect(_turns(tester), 0);
  });

  testWidgets('the keyboard up, the phone shows it upright: the app too, while it is', (tester) async {
    await _pump(tester, const Size(390, 844), always: true);
    expect(_turns(tester), 1);
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pump();
    expect(_turns(tester), 0);
    expect(find.text('0 taps, 390x844'), findsOneWidget);
    tester.view.resetViewInsets();
    await tester.pump();
    expect(_turns(tester), 1);
    expect(find.text('0 taps, 844x390'), findsOneWidget);
  });
}
