import 'package:latlong2/latlong.dart';

enum MissionCommandType {
  waypoint,
  takeoff,
  land,
  rtl,
  vtolTakeoff,
  vtolLand,
  loiterUnlim,
  loiterTime,
  roi,
  transitionToFw,
  transitionToMc
}

extension MissionCommandTypeExtension on MissionCommandType {
  int get mavCmd {
    switch (this) {
      case MissionCommandType.waypoint: return 16;
      case MissionCommandType.takeoff: return 22;
      case MissionCommandType.land: return 21;
      case MissionCommandType.rtl: return 20;
      case MissionCommandType.vtolTakeoff: return 84;
      case MissionCommandType.vtolLand: return 85;
      case MissionCommandType.loiterUnlim: return 17;
      case MissionCommandType.loiterTime: return 19;
      case MissionCommandType.roi: return 195;
      case MissionCommandType.transitionToFw: return 3000;
      case MissionCommandType.transitionToMc: return 3000;
    }
  }

  /// MAV_CMD_DO_VTOL_TRANSITION (3000) için param1 = hedef MAV_VTOL_STATE.
  ///
  /// MAV_VTOL_STATE_MC = 3, MAV_VTOL_STATE_FW = 4. QGC de
  /// (Vehicle::vtolInFwdFlight) bu eşlemeyi kullanır. Geçiş komutu olmayan
  /// öğeler için null döner.
  ///
  /// Eşleme burada tutuluyor ki hem canlı komut yolu (MavlinkService) hem
  /// görev yükleme yolu (MissionService) tek kaynaktan beslensin — ikisi ayrı
  /// yazıldığında görev yolundaki eşleme ters kalmıştı.
  double? get vtolTransitionState {
    switch (this) {
      case MissionCommandType.transitionToFw: return 4.0; // MAV_VTOL_STATE_FW
      case MissionCommandType.transitionToMc: return 3.0; // MAV_VTOL_STATE_MC
      default: return null;
    }
  }

  String get label {
    switch (this) {
      case MissionCommandType.waypoint: return 'Ara Nokta (Git)';
      case MissionCommandType.takeoff: return 'Kalkış (Sabit Kanat)';
      case MissionCommandType.land: return 'İniş (Sabit Kanat)';
      case MissionCommandType.rtl: return 'Eve Dönüş (RTL)';
      case MissionCommandType.vtolTakeoff: return 'VTOL Kalkış (Dikey)';
      case MissionCommandType.vtolLand: return 'VTOL İniş (Dikey)';
      case MissionCommandType.loiterUnlim: return 'Süresiz Bekleme (Daire)';
      case MissionCommandType.loiterTime: return 'Süreli Bekleme';
      case MissionCommandType.roi: return 'Kamerayı Çevir (ROI)';
      case MissionCommandType.transitionToFw: return 'Sabit Kanata Geç (FW)';
      case MissionCommandType.transitionToMc: return 'Multikoptere Geç (MC)';
    }
  }
}

class MissionWaypoint {
  LatLng position;
  double altitude;
  MissionCommandType commandType;
  double param1; // Default for delays/hold times
  double param2; // Acceptance radius / etc.
  double param3; // Pass radius
  double param4; // Yaw
  
  bool autoContinue;
  int frame; // MAV_FRAME, default to MAV_FRAME_GLOBAL_RELATIVE_ALT_INT (6)

  /// QGC, görev öğelerinde bekleme süresi / kabul yarıçapı / geçiş yarıçapı
  /// için sayısal 0 gönderir; yalnızca yaw NaN olabilir ("yaw'ı serbest
  /// bırak"). NaN bırakılan param1-param3 PX4'ün görev fizibilite kontrolünde
  /// öğenin reddedilmesine yol açabiliyordu.
  MissionWaypoint({
    required this.position,
    this.altitude = 50.0,
    this.commandType = MissionCommandType.waypoint,
    this.param1 = 0.0,
    this.param2 = 0.0,
    this.param3 = 0.0,
    this.param4 = double.nan, // Yaw: NaN = serbest
    this.autoContinue = true,
    this.frame = 6,
  });
}
