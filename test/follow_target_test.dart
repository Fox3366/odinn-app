import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:muninn_iha_v2/services/follow_service.dart';

/// FOLLOW_TARGET paketinin MAVLink spec'ine ve QGC'nin referans
/// implementasyonuna (FollowMe::_sendGCSMotionReport) uygunluğunu doğrular.
///
/// Bu testler, heading yetenek bitinin `1 << 2` yazılmış olması nedeniyle
/// eklendi: bit 2 ACCEL'dir, araca yanlış bir yetenek bildiriliyordu.
void main() {
  group('est_capabilities bit konumları', () {
    test('MAVLink spec ile eşleşir (POS=0, VEL=1, ACCEL=2, ATT+RATES=3)', () {
      expect(FollowService.estCapPos, 0);
      expect(FollowService.estCapVel, 1);
      expect(FollowService.estCapAccel, 2);
      expect(FollowService.estCapAttRates, 3);
    });

    test('heading QGC ile aynı bitte (MotionCapability::HEADING = 4)', () {
      expect(FollowService.estCapHeading, 4);
    });

    test('heading biti ACCEL bitinden farklıdır', () {
      // Regresyon koruması: heading `1 << 2` (ACCEL) olarak yazılmıştı.
      expect(FollowService.estCapHeading, isNot(equals(FollowService.estCapAccel)));
    });

    test('bit maskeleri beklenen sayısal değerleri üretir', () {
      expect(1 << FollowService.estCapPos, 1);
      expect(1 << FollowService.estCapVel, 2);
      expect(1 << FollowService.estCapAccel, 4);
      expect(1 << FollowService.estCapAttRates, 8);
      expect(1 << FollowService.estCapHeading, 16);
    });

    test('konum + hız + yönelme maskesi 19 eder', () {
      final mask = (1 << FollowService.estCapPos) |
          (1 << FollowService.estCapVel) |
          (1 << FollowService.estCapHeading);
      expect(mask, 19);
      // İvme ve yönelme+açısal hız bitleri set EDİLMEMELİ: bu alanlar
      // sıfır (bilinmiyor) gönderiliyor.
      expect(mask & (1 << FollowService.estCapAccel), 0);
      expect(mask & (1 << FollowService.estCapAttRates), 0);
    });
  });

  group('NED hız bileşenleri', () {
    // QGC: vx = cos(direction) * velocity, vy = sin(direction) * velocity
    double vx(double headingDeg, double speed) =>
        math.cos(headingDeg * math.pi / 180.0) * speed;
    double vy(double headingDeg, double speed) =>
        math.sin(headingDeg * math.pi / 180.0) * speed;

    test('kuzeye hareket tamamen vx (kuzey) bileşenidir', () {
      expect(vx(0.0, 5.0), closeTo(5.0, 1e-9));
      expect(vy(0.0, 5.0), closeTo(0.0, 1e-9));
    });

    test('doğuya hareket tamamen vy (doğu) bileşenidir', () {
      expect(vx(90.0, 5.0), closeTo(0.0, 1e-9));
      expect(vy(90.0, 5.0), closeTo(5.0, 1e-9));
    });

    test('güneye hareket negatif vx üretir', () {
      expect(vx(180.0, 3.0), closeTo(-3.0, 1e-9));
    });

    test('hız büyüklüğü yön ne olursa olsun korunur', () {
      for (final hdg in [0.0, 37.0, 90.0, 213.0, 359.0]) {
        final mag = math.sqrt(math.pow(vx(hdg, 7.5), 2) + math.pow(vy(hdg, 7.5), 2));
        expect(mag, closeTo(7.5, 1e-9));
      }
    });
  });
}
