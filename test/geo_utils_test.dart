import 'package:flutter_test/flutter_test.dart';
import 'package:muninn_iha_v2/core/geo_utils.dart';
import 'package:muninn_iha_v2/models/command_result.dart';
import 'package:muninn_iha_v2/models/drone_telemetry.dart';

void main() {
  group('haversineMeters', () {
    test('aynı nokta için 0 döner', () {
      expect(haversineMeters(39.92077, 32.85411, 39.92077, 32.85411), 0.0);
    });

    test('enlem farkı metreye doğru çevrilir', () {
      // 0.001 derece enlem ~ 111.2 m
      final d = haversineMeters(39.0, 32.0, 39.001, 32.0);
      expect(d, closeTo(111.2, 1.0));
    });

    test('simetriktir', () {
      final a = haversineMeters(39.92, 32.85, 40.19, 29.06);
      final b = haversineMeters(40.19, 29.06, 39.92, 32.85);
      expect(a, closeTo(b, 0.001));
    });

    test('Ankara-İstanbul arası yaklaşık 350 km', () {
      final d = haversineMeters(39.92077, 32.85411, 41.00824, 28.97836);
      expect(d / 1000.0, closeTo(351.0, 10.0));
    });
  });

  group('CommandResult', () {
    test('sadece MAV_RESULT_ACCEPTED kabul sayılır', () {
      expect(const CommandResult(command: 400, result: 0, label: 'ARM').accepted, isTrue);
      for (final r in [1, 2, 3, 4, 5]) {
        expect(CommandResult(command: 400, result: r, label: 'ARM').accepted, isFalse);
      }
    });

    test('bilinmeyen sonuç kodu ham değeriyle gösterilir', () {
      expect(const CommandResult(command: 22, result: 9, label: 'TAKEOFF').resultText,
          contains('9'));
    });
  });

  group('DroneTelemetry', () {
    test('aynı değerler eşit sayılır (gereksiz rebuild olmaz)', () {
      const a = DroneTelemetry(batteryPercent: 80, altitude: 120.5);
      const b = DroneTelemetry(batteryPercent: 80, altitude: 120.5);
      expect(a, equals(b));
    });

    test('tek alan değişse eşitlik bozulur', () {
      const a = DroneTelemetry(batteryPercent: 80);
      const b = DroneTelemetry(batteryPercent: 79);
      expect(a, isNot(equals(b)));
    });

    test('GPS fix etiketleri', () {
      expect(const DroneTelemetry(gpsFixType: 0).gpsFixLabel, 'YOK');
      expect(const DroneTelemetry(gpsFixType: 3).gpsFixLabel, '3D');
      expect(const DroneTelemetry(gpsFixType: 6).gpsFixLabel, 'RTK Fix');
      expect(const DroneTelemetry(gpsFixType: 99).gpsFixLabel, '?');
    });
  });
}
