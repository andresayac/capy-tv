// In a phone's browser Flutter draws in JavaScript, on the page's own thread: the app gives it
// less to draw, as on a device with less to spare.
import 'package:flutter_test/flutter_test.dart';
import 'package:iptv_player/device.dart';

void main() {
  tearDown(() => touchBrowser = false);

  test('a computer: the most, and moving backdrops', () {
    expect(deviceTier, DeviceTier.high);
    expect(movingBackdrops, isTrue);
  });

  test("a phone's browser: fewer images kept and fetched at once, and backdrops that stand still", () {
    touchBrowser = true;
    expect(deviceTier, DeviceTier.medium);
    expect(imageBudget.decodedMb, 100);
    expect(imageBudget.downloads, 6);
    expect(movingBackdrops, isFalse);
  });
}
