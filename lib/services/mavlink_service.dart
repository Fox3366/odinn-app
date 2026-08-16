import 'dart:async';
import 'package:flutter/foundation.dart';

import 'package:dart_mavlink/mavlink.dart';
import 'package:dart_mavlink/dialects/common.dart';

import '../models/command_result.dart';
import 'udp_socket_service.dart';

/// MAVLink paket parse, heartbeat gönderimi ve COMMAND_ACK dinlemesinden sorumludur.
/// Follow Me mantığı FollowService'e taşındı.
/// UDP soket açma UdpSocketService'e taşındı.
class MavlinkService {
  static final MavlinkService _instance = MavlinkService._internal();
  factory MavlinkService() => _instance;
  MavlinkService._internal();

  String _host = '10.0.2.2';
  int    _port = 14540;

  final _udp    = UdpSocketService(port: 14551);
  final _parser = MavlinkParser(MavlinkDialectCommon());

  int _sequence      = 0;
  final int _systemId    = 254;
  final int _componentId = 190;

  int? droneSystemId;
  int? droneComponentId;

  /// Drone'un son bilinen konumu — FollowService tarafından okunur.
  double droneLat = 0.0;
  double droneLon = 0.0;
  double droneAltAmsl = 0.0;

  /// GLOBAL_POSITION_INT hiç gelmediyse [droneAltAmsl] anlamsızdır (0.0).
  /// Takeoff gibi mutlak irtifa isteyen komutlar bunu kontrol etmelidir.
  bool hasGlobalPosition = false;

  int vtolState = 0; // 0: Undefined, 1: Transition, 3: MC, 4: FW

  /// MAV_LANDED_STATE — 0: Bilinmiyor, 1: Yerde, 2: Havada, 3: Kalkış, 4: İniş.
  int landedState = 0;

  int _customMode = 0;
  bool _isArmed = false;

  /// Aracın motorları çalışıyor mu? (HEARTBEAT.base_mode)
  bool get isArmed => _isArmed;

  /// Araç yerde olduğunu BİLDİRİYOR mu?
  ///
  /// Durum bilinmiyorsa (MAV_LANDED_STATE_UNDEFINED) false döner — "yerde
  /// değil" varsayımı yapılmaz, yalnızca "yerde olduğunu bilmiyoruz" denir.
  bool get isOnGround => landedState == 1;

  /// Araç havada olduğunu BİLDİRİYOR mu? (kalkış safhası dahil)
  bool get isAirborne => landedState == 2 || landedState == 3;

  /// PX4 custom_mode yerleşimi: bit 16-23 main_mode, bit 24-31 sub_mode.
  int get px4MainMode => (_customMode >> 16) & 0xFF;
  int get px4SubMode => (_customMode >> 24) & 0xFF;

  /// Araç, BİLDİRDİĞİ uçuş moduna göre Follow Me'de mi?
  ///
  /// QGC (FollowMe::_isFollowFlightMode) hedef akışını yalnızca aracın
  /// bildirdiği mod Follow olduğunda yayınlar; modu komut edip varsaymaz.
  bool get isInFollowMode =>
      px4MainMode == _px4MainAuto && px4SubMode == _px4SubFollow;

  // --- Bağlantı stream ---
  final _connCtrl = StreamController<bool>.broadcast();
  Stream<bool> get connectionStream => _connCtrl.stream;
  bool _isConnected = false;
  bool get isConnected => _isConnected;

  // --- ACK stream ---
  final _ackCtrl = StreamController<CommandResult>.broadcast();
  Stream<CommandResult> get commandAckStream => _ackCtrl.stream;

  /// Komut gönderilmeden önce yerel olarak reddedilirse (soket kapalı, drone
  /// tanımlı değil, irtifa referansı yok) sebebi buradan yayınlanır.
  /// UI bu mesajı gösterip "yanıt bekleniyor" kilidini açmalıdır.
  final _errorCtrl = StreamController<String>.broadcast();
  Stream<String> get errorStream => _errorCtrl.stream;

  // --- Raw frame stream (TelemetryService tarafından dinlenir) ---
  final _rawFrameCtrl = StreamController<MavlinkFrame>.broadcast();
  Stream<MavlinkFrame> get rawFrameStream => _rawFrameCtrl.stream;

  final Stopwatch _uptime = Stopwatch()..start();

  Timer? _keepAliveTimer;
  Timer? _timeoutTimer;
  final Map<int, Timer> _pendingCommands = {};

  /// Yalnızca bizim gönderdiğimiz komutlara ait ACK'ler UI'a iletilir.
  static const Set<int> _ownCommands = {21, 22, 34, 176, 192, 400, 3000};

  // ─── MAVLink sabitleri (QGC referans alınarak) ────────────────────────────

  /// MAV_FRAME_GLOBAL — enlem/boylam WGS84, irtifa AMSL.
  /// QGC, DO_ORBIT ve DO_REPOSITION'ı bu frame ile COMMAND_INT olarak gönderir.
  static const int _mavFrameGlobal = 0;

  /// MAV_DO_REPOSITION_FLAGS_CHANGE_MODE — aracı guided moda geçirir.
  static const double _repositionFlagsChangeMode = 1.0;

  /// ORBIT_YAW_BEHAVIOUR_UNCHANGED — aracın mevcut/varsayılan yaw davranışını korur.
  ///
  /// Önceden 4.0 gönderiliyordu; 4 = ORBIT_YAW_BEHAVIOUR_RC_CONTROLLED'dır ve
  /// RC girişi olmayan bir kurulumda yaw'ı kumandaya devreder.
  static const double _orbitYawBehaviourUnchanged = 5.0;

  /// PX4 custom_mode: main_mode = AUTO.
  static const int _px4MainAuto = 4;
  static const int _px4SubMission = 4;
  static const int _px4SubRtl = 5;
  static const int _px4SubLand = 6;
  static const int _px4SubFollow = 8;

  /// SET_MODE (176) ACK'i geldiğinde UI'da gösterilecek etiket.
  /// LAND/RTL/HOLD gibi eylemler PX4'te mod değişimiyle yapıldığı için
  /// ham "SET_MODE" yerine eylemin adı gösterilir.
  String _modeLabel = 'MOD DEĞİŞİMİ';

  /// Görev modu ACK'i kabul edilirse ARM gönderilecek mi?
  /// QGC'nin startMission akışı: önce modu doğrula, sonra ARM et.
  bool _armAfterModeAck = false;

  /// UDP soketi açılamadıysa sebebi; açıldıysa null.
  String? get socketError => _udp.isOpen ? null : _udp.lastError;

  bool _started = false;

  Future<bool> init() async {
    final ok = await _udp.bind((dg) => _parser.parse(dg.data));
    _startKeepAlive();
    return ok;
  }

  void setTarget(String host, int port) {
    _host = host;
    _port = port;
  }

  void _startKeepAlive() {
    // MavlinkParser'in stream'i tek abonelik (single-subscription) destekler;
    // init() iki kez cagrilirsa ikinci listen() exception firlatir.
    if (_started) return;
    _started = true;
    _keepAliveTimer = Timer.periodic(const Duration(seconds: 1), (_) => sendHeartbeat());
    _parser.stream.listen(_onFrame);
  }

  void _onFrame(MavlinkFrame frame) {
    // TelemetryService'e ham frame ilet
    if (!_rawFrameCtrl.isClosed) _rawFrameCtrl.add(frame);

    if (frame.message is Heartbeat) {
      final hb = frame.message as Heartbeat;
      // Sadece otopilotlardan gelen heartbeat'leri dikkate al (GCS veya MAVProxy'i yoksay)
      // MAV_AUTOPILOT_PX4 = 12, type 6 = GCS
      if (hb.autopilot == 12 && hb.type != 6) {
        droneSystemId    = frame.systemId;
        droneComponentId = frame.componentId;
        _customMode      = hb.customMode;
        _isArmed         = (hb.baseMode & 128) != 0; // MAV_MODE_FLAG_SAFETY_ARMED
        _updateConnection(true);
      }
    }
    // Konum ve VTOL durumu YALNIZCA tanınan araçtan alınır.
    //
    // Bu filtre olmadan hatta bulunan baska bir MAVLink dugumunun (MAVProxy,
    // ikinci bir GCS, baska bir arac) GLOBAL_POSITION_INT'i droneLat/droneLon/
    // droneAltAmsl uzerine yaziyordu. Bu degerler ORBIT merkezi, REPOSITION
    // hedefi ve TAKEOFF irtifa referansi olarak kullanildigi icin yabanci bir
    // konum aracin yanlis yere ya da yanlis irtifaya gitmesine yol acabilir.
    if (droneSystemId != null && frame.systemId != droneSystemId) return;

    if (frame.message is GlobalPositionInt) {
      final pos = frame.message as GlobalPositionInt;
      droneLat = pos.lat / 1e7;
      droneLon = pos.lon / 1e7;
      droneAltAmsl = pos.alt / 1000.0;
      hasGlobalPosition = true;
    }
    if (frame.message is ExtendedSysState) {
      final st = frame.message as ExtendedSysState;
      vtolState = st.vtolState;
      landedState = st.landedState;
    }
    if (frame.message is CommandAck) {
      _handleAck(frame.message as CommandAck);
    }
  }

  void _updateConnection(bool status) {
    if (_isConnected != status) {
      _isConnected = status;
      _connCtrl.add(status);
    }
    _timeoutTimer?.cancel();
    _timeoutTimer = Timer(const Duration(seconds: 15), () {
      _isConnected = false;
      // Bagli degilken elde kalan konum artik gecerli degil. Temizlenmezse
      // bagi kopmus bir aracin eski koordinatlari ORBIT/REPOSITION hedefi
      // olarak kullanilabiliyordu.
      hasGlobalPosition = false;
      droneLat = 0.0;
      droneLon = 0.0;
      droneAltAmsl = 0.0;
      landedState = 0;
      _isArmed = false;
      _armAfterModeAck = false;
      _connCtrl.add(false);
    });
  }

  void _handleAck(CommandAck ack) {
    // COMMAND_ACK'in hedefi biz miyiz? Aynı MAVProxy bağlantısında QGC de
    // varsa onun komutlarının yanıtları da bize düşer; targetSystem alanı
    // MAVLink 2 eklentisi olduğu için 0 gelmesi "bilinmiyor" demektir.
    if (ack.targetSystem != 0 && ack.targetSystem != _systemId) {
      return;
    }

    if (!_ownCommands.contains(ack.command)) {
      debugPrint('ACK yoksayildi - CMD #${ack.command}');
      return;
    }

    // Timer'ı iptal et
    _pendingCommands[ack.command]?.cancel();
    _pendingCommands.remove(ack.command);

    final result = CommandResult(
      command: ack.command,
      result:  ack.result,
      label:   _label(ack.command),
    );
    debugPrint('ACK - ${result.label}: ${result.resultText}');
    if (!_ackCtrl.isClosed) _ackCtrl.add(result);

    // QGC'nin startMission akisi: mod degisimi DOGRULANDIKTAN sonra ARM edilir.
    // Onceden mod komutunun ardindan 500 ms sabit gecikmeyle kosulsuz ARM
    // gonderiliyordu; mod reddedilse bile motorlar calisiyordu.
    if (ack.command == 176 && _armAfterModeAck) {
      _armAfterModeAck = false;
      if (result.accepted) {
        sendArmDisarm(true);
      } else {
        _reject('Görev moduna geçilemedi — ARM gönderilmedi.');
      }
    }
  }

  String _label(int cmd) {
    switch (cmd) {
      case 21:   return 'LAND';
      case 22:   return 'TAKEOFF';
      case 34:   return 'ORBIT';
      case 176:  return _modeLabel;
      case 192:  return 'KONUM KOMUTU';
      case 400:  return 'ARM/DISARM';
      case 3000: return 'VTOL GEÇİŞ';
      default:   return 'CMD_$cmd';
    }
  }

  /// Komut yerel olarak reddedildiğinde UI'ı bilgilendirir.
  void _reject(String reason) {
    debugPrint('Komut gonderilemedi: $reason');
    if (!_errorCtrl.isClosed) _errorCtrl.add(reason);
  }

  /// Komut göndermeye hazır mıyız?
  bool _ready() {
    if (droneSystemId == null || droneComponentId == null) {
      _reject('Araç henüz tanınmadı (heartbeat yok) — komut gönderilmedi.');
      return false;
    }
    if (!_udp.isOpen) {
      _reject(_udp.lastError ?? 'UDP soketi kapalı — komut gönderilmedi.');
      return false;
    }
    return true;
  }

  // ─── Komut API'si ─────────────────────────────────────────────────────────

  void sendHeartbeat() {
    sendMessage(Heartbeat(
      type: 6, autopilot: 8, baseMode: 0,
      customMode: 0, systemStatus: 4, mavlinkVersion: 3,
    ));
  }

  void sendArmDisarm(bool arm) {
    _sendCommand(400, p1: arm ? 1.0 : 0.0);
  }

  /// LAND — bulunulan yere iniş.
  ///
  /// QGC (PX4FirmwarePlugin::guidedModeLand) MAV_CMD_NAV_LAND göndermez,
  /// aracı PX4'ün AUTO_LAND moduna alır. Mod değişimi PX4'te her uçuş
  /// safhasında kabul edilirken NAV_LAND komutu bazı durumlarda reddedilir.
  void sendLand() => _setPx4Mode(_px4MainAuto, _px4SubLand, label: 'LAND');

  /// Takeoff — verilen irtifaya kalkış.
  ///
  /// COMMAND_LONG ile gönderilen MAV_CMD_NAV_TAKEOFF'ta param7 AMSL irtifadır;
  /// bu yüzden aracın mevcut AMSL irtifasının üzerine ekleriz. Araçtan hiç
  /// GLOBAL_POSITION_INT gelmediyse referans irtifa 0 olur ve komut deniz
  /// seviyesine kalkış anlamına gelir — bu durumda komut gönderilmez.
  void sendTakeoff(double altitude) {
    if (!_ready()) return;
    if (!hasGlobalPosition) {
      _reject('İHA konumu/irtifası henüz alınmadı — kalkış komutu gönderilmedi.');
      return;
    }
    sendMessage(CommandLong(
      targetSystem: droneSystemId!, targetComponent: droneComponentId!,
      command: 22, confirmation: 0,
      param1: -1, param2: 0, param3: 0, param4: double.nan,
      param5: double.nan, param6: double.nan, param7: droneAltAmsl + altitude,
    ));
  }

  /// RTL — Return to Launch, PX4'te main_mode = 4 (AUTO), sub_mode = 5 (RTL)
  void sendRtl() => _setPx4Mode(_px4MainAuto, _px4SubRtl, label: 'RTL');

  /// Mission Start — PX4'te main_mode = 4 (AUTO), sub_mode = 4 (MISSION)
  ///
  /// QGC (PX4FirmwarePlugin::startMission) önce mod değişimini DOĞRULAR
  /// (_setFlightModeAndValidate), yalnızca başarılıysa ARM eder
  /// (_armVehicleAndValidate). Burada da ARM, SET_MODE'un COMMAND_ACK'i
  /// kabul geldikten sonra [_handleAck] içinde gönderilir.
  void sendMissionStart() {
    if (!_ready()) return;
    _armAfterModeAck = true;
    _setPx4Mode(_px4MainAuto, _px4SubMission, label: 'GÖREV MODU');
  }

  /// HOLD / PAUSE — aracı bulunduğu noktada durdurur.
  ///
  /// QGC (PX4FirmwarePlugin::pauseVehicle) bunu tek bir DO_REPOSITION ile
  /// yapar: hız -1 (değiştirme), flag = CHANGE_MODE, yaw/enlem/boylam/irtifa
  /// hepsi NaN — yani "neresi olduğunu sen bul, orada kal".
  ///
  /// Önceki uygulama AUTO_LOITER moduna geçip ardından aracın SON BİLİNEN
  /// koordinatlarına REPOSITION gönderiyordu. O koordinatlar gecikmeli,
  /// bayat ya da (systemId filtresi olmadığı için) başka bir düğüme ait
  /// olabildiğinden araç bulunduğu yerde durmak yerine o hedefe — irtifa
  /// dahil — gitmeye çalışabiliyordu.
  void sendHold() {
    if (!_ready()) return;
    _modeLabel = 'HOLD';
    sendMessage(CommandLong(
      targetSystem: droneSystemId!, targetComponent: droneComponentId!,
      command: 192, confirmation: 0,
      param1: -1.0,                        // Yer hızını değiştirme
      param2: _repositionFlagsChangeMode,  // Guided moda geç
      param3: 0.0,                         // Rezerve
      param4: double.nan,                  // Yaw değiştirme
      param5: double.nan,                  // Enlem değiştirme
      param6: double.nan,                  // Boylam değiştirme
      param7: double.nan,                  // İrtifa değiştirme
    ));
  }

  /// Stabilize modu — PX4'te main_mode = 7 (STABILIZED)
  void sendStabilize() => _setPx4Mode(7, 0, label: 'STABİLİZE');

  /// Follow modu — PX4'te main_mode = 4 (AUTO), sub_mode = 8 (FOLLOW_TARGET)
  void sendFollowMode() =>
      _setPx4Mode(_px4MainAuto, _px4SubFollow, label: 'FOLLOW MODU');

  void sendVtolTransition({required bool toMulticopter}) {
    _sendCommand(3000, p1: toMulticopter ? 3.0 : 4.0);
  }

  /// ORBIT — aracın mevcut konumu etrafında daire çizmesi.
  ///
  /// QGC (Vehicle::guidedModeOrbit) bunu COMMAND_INT + MAV_FRAME_GLOBAL ile
  /// gönderir; enlem/boylam int32 (derece × 1e7), irtifa ise AMSL float'tır.
  /// COMMAND_LONG'da param5/param6 float32 olduğu için hem hassasiyet kaybı
  /// olur hem de frame alanı bulunmadığından irtifanın hangi referansa göre
  /// yorumlanacağı araca kalır.
  void sendOrbit({double radius = 50.0}) {
    if (!_ready()) return;

    // QGC: "Unable to go to location, vehicle position not known."
    // Konum bilinmeden merkez/irtifa gönderilemez. NaN merkez göndermek
    // yerine komutu hiç göndermiyoruz ki araç tanımsız bir hedefe gitmesin.
    if (!hasGlobalPosition || droneLat == 0.0 || droneLon == 0.0) {
      _reject('İHA konumu henüz alınmadı — orbit komutu gönderilmedi.');
      return;
    }

    sendCommandInt(
      command: 34,
      frame: _mavFrameGlobal,
      param1: radius,                       // Yarıçap (m), işaret = dönüş yönü
      param2: double.nan,                   // Hız: aracın varsayılanı
      param3: _orbitYawBehaviourUnchanged,  // Yaw davranışı: değiştirme
      param4: double.nan,                   // Tur sayısı: aracın varsayılanı
      lat: droneLat,
      lon: droneLon,
      alt: droneAltAmsl,                    // AMSL — MAV_FRAME_GLOBAL
    );
  }

  /// DO_REPOSITION — aracı belirtilen koordinata yönlendirir.
  ///
  /// QGC (PX4FirmwarePlugin::guidedModeGotoLocation) ile aynı parametreler:
  /// hız -1 (değiştirme), flag = CHANGE_MODE, param3 = 0, yaw = NaN.
  /// Konum COMMAND_INT içinde 1e7 ölçekli tam sayı olarak taşınır.
  void sendReposition(double lat, double lon, double alt) {
    if (!_ready()) return;
    sendCommandInt(
      command: 192,
      frame: _mavFrameGlobal,
      param1: -1.0,
      param2: _repositionFlagsChangeMode,
      param3: 0.0,
      param4: double.nan,
      lat: lat,
      lon: lon,
      alt: alt, // AMSL
    );
  }

  void sendFollowTarget({
    required double lat,
    required double lon,
    required double alt,
    required List<double> vel,
    required List<double> posCov,
    required int estCapabilities,
  }) {
    sendMessage(FollowTarget(
      timestamp:       _uptime.elapsedMilliseconds,
      estCapabilities: estCapabilities,
      lat: (lat * 1e7).toInt(),
      lon: (lon * 1e7).toInt(),
      alt: alt, // Doğrudan cihazın AMSL irtifası
      vel:         Float32List.fromList(vel),
      // acc / attitudeQ / rates: hepsi "bilinmiyor" anlamında sıfır.
      //
      // Spec: acc "(0,0,0) for unknown", attitude_q "(0 0 0 0 for unknown)",
      // rates "(0 0 0 for unknown)". QGC (FirmwarePlugin::sendGCSMotionReport)
      // bu alanlara hiç dokunmaz, sıfır bırakır.
      //
      // attitudeQ önceden birim quaternion [1,0,0,0] gönderiliyordu. Birim
      // quaternion "bilinmiyor" demek değildir — "yönelme 0°, tam kuzey"
      // demektir; yani her pakette araca hedefin kuzeye baktığı bildiriliyordu.
      acc:         Float32List(3),
      attitudeQ:   Float32List(4),
      rates:       Float32List(3),
      positionCov: Float32List.fromList(posCov),
      customState: 0,
    ));
  }

  // ─── İç yardımcılar ───────────────────────────────────────────────────────

  void _sendCommand(int cmd, {double p1 = 0, double p2 = 0}) {
    if (!_ready()) return;
    sendMessage(CommandLong(
      targetSystem: droneSystemId!, targetComponent: droneComponentId!,
      command: cmd, confirmation: 0,
      param1: p1, param2: p2,
      param3: 0, param4: 0, param5: 0, param6: 0, param7: 0,
    ));
  }

  /// COMMAND_INT gönderir.
  ///
  /// Konum taşıyan komutlarda (DO_ORBIT, DO_REPOSITION) QGC'nin tercih ettiği
  /// yol budur: enlem/boylam int32 olarak 1e7 ölçeğinde taşınır, böylece
  /// COMMAND_LONG'un float32 hassasiyet kaybı yaşanmaz; [frame] alanı da
  /// irtifanın hangi referansa göre yorumlanacağını belirsizlikten kurtarır.
  void sendCommandInt({
    required int command,
    required int frame,
    required double param1,
    required double param2,
    required double param3,
    required double param4,
    required double lat,
    required double lon,
    required double alt,
  }) {
    if (!_ready()) return;
    sendMessage(CommandInt(
      targetSystem: droneSystemId!, targetComponent: droneComponentId!,
      command: command,
      frame: frame,
      current: 0,
      autocontinue: 0,
      param1: param1, param2: param2, param3: param3, param4: param4,
      x: (lat * 1e7).round(),
      y: (lon * 1e7).round(),
      z: alt,
    ));
  }

  /// SET_MODE (CMD 176) PX4 için: param1=1 (MAV_MODE_FLAG_CUSTOM_MODE_ENABLED)
  /// param2=mainMode, param3=subMode
  ///
  /// [label] ACK geldiğinde UI'da gösterilir: PX4'te LAND/RTL/HOLD gibi
  /// eylemler mod değişimiyle yapıldığı için kullanıcıya "SET_MODE" yerine
  /// bastığı butonun adı gösterilir.
  void _setPx4Mode(int mainMode, int subMode, {String label = 'MOD DEĞİŞİMİ'}) {
    if (!_ready()) return;
    _modeLabel = label;
    sendMessage(CommandLong(
      targetSystem: droneSystemId!, targetComponent: droneComponentId!,
      command: 176, confirmation: 0,
      param1: 1, param2: mainMode.toDouble(), param3: subMode.toDouble(),
      param4: 0, param5: 0, param6: 0, param7: 0,
    ));
  }

  void sendMessage(MavlinkMessage msg) {
    final frame = MavlinkFrame.v2(_sequence, _systemId, _componentId, msg);
    _udp.send(frame.serialize(), _host, _port);
    _sequence = (_sequence + 1) & 0xFF;

    // Timeout takibi — ORBIT ve REPOSITION artik COMMAND_INT ile gittigi icin
    // her iki mesaj tipi de izlenir; aksi halde bu komutlar ACK gelmezse
    // "yanit bekleniyor" kilidini kalici birakirdi.
    final int? trackedCmd = msg is CommandLong
        ? msg.command
        : (msg is CommandInt ? msg.command : null);

    if (trackedCmd != null && _ownCommands.contains(trackedCmd)) {
      final cmd = trackedCmd;
      _pendingCommands[cmd]?.cancel();
      _pendingCommands[cmd] = Timer(const Duration(seconds: 5), () {
        _pendingCommands.remove(cmd);
        if (!_ackCtrl.isClosed) {
          _ackCtrl.add(CommandResult(
            command: cmd,
            result: 3, // 3 = Timeout
            label: _label(cmd),
          ));
        }
      });
    }
  }

  void dispose() {
    _keepAliveTimer?.cancel();
    _timeoutTimer?.cancel();
    for (final t in _pendingCommands.values) { t.cancel(); }
    _pendingCommands.clear();
    _udp.close();
    _connCtrl.close();
    _ackCtrl.close();
    _errorCtrl.close();
    _rawFrameCtrl.close();
  }
}
