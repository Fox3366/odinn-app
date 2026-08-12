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
        _updateConnection(true);
      }
    }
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
      hasGlobalPosition = false;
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
  }

  String _label(int cmd) {
    switch (cmd) {
      case 21:   return 'LAND';
      case 22:   return 'TAKEOFF';
      case 34:   return 'ORBIT';
      case 176:  return 'SET_MODE';
      case 192:  return 'REPOSITION';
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

  void sendLand() => _sendCommand(21);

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
  void sendRtl() => _setPx4Mode(4, 5);

  /// Mission Start — PX4'te main_mode = 4 (AUTO), sub_mode = 4 (MISSION)
  void sendMissionStart() {
    _setPx4Mode(4, 4);
    // QGC Standartı: Önce MISSION moduna alınır, ardından ARM edilir.
    Future.delayed(const Duration(milliseconds: 500), () {
      sendArmDisarm(true);
    });
  }

  /// Loiter (askı) modu — PX4'te main_mode = 4 (AUTO), sub_mode = 3 (LOITER)
  void sendHold() {
    _setPx4Mode(4, 3);
    // Drone Follow'da yaklaşma (approaching) safhasındaysa DO_REPOSITION ile ilerliyordur.
    // Mod zaten LOITER olduğu için sadece mod değiştirmek onu durdurmaz, son hedefe gitmeye devam eder.
    // Bu yüzden mevcut konumuna Reposition atarak olduğu yerde durmasını (fren yapmasını) sağlıyoruz.
    if (hasGlobalPosition && droneLat != 0.0 && droneLon != 0.0) {
      sendReposition(droneLat, droneLon, droneAltAmsl);
    }
  }

  /// Stabilize modu — PX4'te main_mode = 7 (STABILIZED)
  void sendStabilize() => _setPx4Mode(7, 0);

  /// Follow modu — PX4'te main_mode = 4 (AUTO), sub_mode = 8 (FOLLOW_TARGET)
  void sendFollowMode() => _setPx4Mode(4, 8);

  void sendVtolTransition({required bool toMulticopter}) {
    _sendCommand(3000, p1: toMulticopter ? 3.0 : 4.0);
  }

  void sendOrbit({double radius = 50.0}) {
    if (!_ready()) return;
    sendMessage(CommandLong(
      targetSystem: droneSystemId!, targetComponent: droneComponentId!,
      command: 34, confirmation: 0,
      param1: radius,     // Yarıçap (metre)
      param2: double.nan, // PX4 otomatik seyir hızını kullanır
      param3: 4.0,        // MAV_ORBIT_YAW_BEHAVIOUR_UNCHANGED
      param4: double.nan, // Varsayılan tur sayısı
      param5: droneLat != 0.0 ? droneLat : double.nan,
      param6: droneLon != 0.0 ? droneLon : double.nan,
      param7: droneAltAmsl != 0.0 ? droneAltAmsl : double.nan,
    ));
  }

  void sendReposition(double lat, double lon, double alt) {
    if (!_ready()) return;
    sendMessage(CommandLong(
      targetSystem: droneSystemId!, targetComponent: droneComponentId!,
      command: 192, confirmation: 0,
      param1: -1,  param2: 1,
      param3: 0,   param4: double.nan,
      param5: lat, param6: lon, param7: alt,
    ));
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
      acc:         Float32List(3),
      attitudeQ:   Float32List.fromList([1.0, 0.0, 0.0, 0.0]),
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

  /// SET_MODE (CMD 176) PX4 için: param1=1 (MAV_MODE_FLAG_CUSTOM_MODE_ENABLED)
  /// param2=mainMode, param3=subMode
  void _setPx4Mode(int mainMode, int subMode) {
    if (!_ready()) return;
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

    // Timeout takibi
    if (msg is CommandLong && _ownCommands.contains(msg.command)) {
      final cmd = msg.command;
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
