import 'package:flutter_test/flutter_test.dart';
import 'package:smart_dehumidifier/models.dart';
import 'package:smart_dehumidifier/theme.dart';

Reading r(double rh, bool on) => Reading(time: DateTime(2026), rh: rh, temp: 30, relayOn: on);

void main() {
  test('Stats: mean, SD, % within 40–60, duty cycle', () {
    final s = Stats.of([r(50, false), r(60, true), r(70, true), r(40, false)])!;
    expect(s.mean, 55);
    expect(s.sd, closeTo(12.91, .01));
    expect(s.inRangePct, 75); // 50, 60, 40 are within 40–60 inclusive
    expect(s.dutyPct, 50);
    expect(s.min, 40);
    expect(s.max, 70);
  });

  test('Zones follow the 60/55 hysteresis band', () {
    expect(zoneOf(null, 60, 55), RhZone.none);
    expect(zoneOf(35, 60, 55), RhZone.dry);
    expect(zoneOf(50, 60, 55), RhZone.comfort);
    expect(zoneOf(55, 60, 55), RhZone.comfort);
    expect(zoneOf(57, 60, 55), RhZone.elevated);
    expect(zoneOf(60, 60, 55), RhZone.humid);
  });

  test('Heat index is above air temperature in humid heat', () {
    expect(heatIndexC(32, 70), greaterThan(32));
  });
}
