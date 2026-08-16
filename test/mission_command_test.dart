import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:muninn_iha_v2/models/mission_waypoint.dart';

/// Görev komutu eşlemelerinin MAVLink tanımlarına uygunluğunu doğrular.
///
/// Bu testler, görev yükleme yolundaki VTOL geçiş parametresinin ters
/// yazılmış olması nedeniyle eklendi: "Sabit Kanata Geç" öğesi araca
/// multikoptere geçiş komutu gönderiyordu.
void main() {
  group('MAV_CMD numaraları', () {
    test('MAVLink common dialect ile eşleşir', () {
      expect(MissionCommandType.waypoint.mavCmd, 16);       // NAV_WAYPOINT
      expect(MissionCommandType.loiterUnlim.mavCmd, 17);    // NAV_LOITER_UNLIM
      expect(MissionCommandType.loiterTime.mavCmd, 19);     // NAV_LOITER_TIME
      expect(MissionCommandType.rtl.mavCmd, 20);            // NAV_RETURN_TO_LAUNCH
      expect(MissionCommandType.land.mavCmd, 21);           // NAV_LAND
      expect(MissionCommandType.takeoff.mavCmd, 22);        // NAV_TAKEOFF
      expect(MissionCommandType.vtolTakeoff.mavCmd, 84);    // NAV_VTOL_TAKEOFF
      expect(MissionCommandType.vtolLand.mavCmd, 85);       // NAV_VTOL_LAND
      expect(MissionCommandType.roi.mavCmd, 195);           // DO_SET_ROI_LOCATION
      expect(MissionCommandType.transitionToFw.mavCmd, 3000); // DO_VTOL_TRANSITION
      expect(MissionCommandType.transitionToMc.mavCmd, 3000);
    });
  });

  group('VTOL geçiş parametresi', () {
    test('sabit kanada geçiş MAV_VTOL_STATE_FW (4) gönderir', () {
      expect(MissionCommandType.transitionToFw.vtolTransitionState, 4.0);
    });

    test('multikoptere geçiş MAV_VTOL_STATE_MC (3) gönderir', () {
      expect(MissionCommandType.transitionToMc.vtolTransitionState, 3.0);
    });

    test('FW ve MC birbirine karıştırılmamıştır', () {
      final fw = MissionCommandType.transitionToFw.vtolTransitionState;
      final mc = MissionCommandType.transitionToMc.vtolTransitionState;
      expect(fw, isNot(equals(mc)));
      expect(fw! > mc!, isTrue, reason: 'MAV_VTOL_STATE: MC=3 < FW=4');
    });

    test('geçiş dışı komutlar için null döner', () {
      expect(MissionCommandType.waypoint.vtolTransitionState, isNull);
      expect(MissionCommandType.land.vtolTransitionState, isNull);
      expect(MissionCommandType.rtl.vtolTransitionState, isNull);
    });
  });

  group('MissionWaypoint varsayılanları', () {
    test('param1-param3 NaN değil sıfırdır', () {
      final wp = MissionWaypoint(position: const LatLng(39.92077, 32.85411));
      expect(wp.param1.isNaN, isFalse);
      expect(wp.param2.isNaN, isFalse);
      expect(wp.param3.isNaN, isFalse);
      expect(wp.param1, 0.0);
      expect(wp.param2, 0.0);
      expect(wp.param3, 0.0);
    });

    test('yaw (param4) serbest bırakmak için NaN kalır', () {
      final wp = MissionWaypoint(position: const LatLng(39.92077, 32.85411));
      expect(wp.param4.isNaN, isTrue);
    });

    test('varsayılan frame GLOBAL_RELATIVE_ALT_INT (6)', () {
      final wp = MissionWaypoint(position: const LatLng(39.92077, 32.85411));
      expect(wp.frame, 6);
    });

    test('her komut tipinin bir etiketi vardır', () {
      for (final cmd in MissionCommandType.values) {
        expect(cmd.label, isNotEmpty);
      }
    });
  });
}
