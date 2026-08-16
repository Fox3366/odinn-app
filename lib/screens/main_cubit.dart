import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';

import 'main_state.dart';
import '../core/app_colors.dart';
import '../models/follow_state.dart';
import '../models/flight_settings.dart';
import '../services/mavlink_service.dart';
import '../services/follow_service.dart';
import '../services/location_service.dart';
import '../services/settings_service.dart';
import '../services/video_service.dart';
import '../services/telemetry_service.dart';
import '../services/flight_timer_service.dart';

class MainCubit extends Cubit<MainState> {
  final _mavlink = MavlinkService();
  final _follow = FollowService();
  final _location = LocationService();
  final _settings = SettingsService();
  final _video = VideoService();
  final _telemetry = TelemetryService();
  final _flightTimer = FlightTimerService();

  StreamSubscription? _connSub;
  StreamSubscription? _followSub;
  StreamSubscription? _ackSub;
  StreamSubscription? _videoSub;
  StreamSubscription? _videoConnSub;
  StreamSubscription? _telemetrySub;
  StreamSubscription? _flightTimerSub;
  StreamSubscription? _mavErrorSub;
  StreamSubscription? _followWarnSub;

  MainCubit() : super(const MainState()) {
    _init();
  }

  Future<void> _init() async {
    await _loadSettings();
    await _initSystem();
    await _initVideo();
    _initTelemetry();
  }

  Future<void> _loadSettings() async {
    final s = await _settings.load();
    final fs = await _settings.loadFlightSettings();
    emit(state.copyWith(ip: s.ip, port: s.port, flightSettings: fs));
    _mavlink.setTarget(s.ip, s.port);
    _video.setTarget(s.ip);
    _follow.applySettings(fs);
  }

  Future<void> _initSystem() async {
    // UDP soketi acilamadiysa uygulama sessizce "baglanti yok" gorunur;
    // sebebi kullaniciya soyle.
    final sockErr = _mavlink.socketError;
    if (sockErr != null) {
      emitMessage(sockErr, Icons.wifi_off, AppColors.red);
    }

    await _location.requestPermissions(
      onWarning: (msg) => emitMessage(msg, Icons.warning_amber, Colors.orange),
    );

    await _location.startListening(
      onPosition: (Position p) {
        _follow.updateGcsPosition(p);
        _telemetry.updateGcsPosition(p.latitude, p.longitude);
        emit(state.copyWith(lat: p.latitude, lon: p.longitude, alt: p.altitude));
      },
      onError: (e) => debugPrint('GPS Hatası: $e'),
    );

    emit(state.copyWith(isConnected: _mavlink.isConnected));
    _connSub = _mavlink.connectionStream.listen((v) {
      emit(state.copyWith(isConnected: v));
      if (!v) {
        HapticFeedback.heavyImpact();
        emitMessage('BAĞLANTI KOPTU!', Icons.warning, AppColors.red);
      }
    });

    emit(state.copyWith(followState: _follow.currentState));
    _followSub = _follow.stateStream.listen((s) {
      bool followActive = state.followActive;
      if (s == FollowState.idle) followActive = false;
      emit(state.copyWith(followState: s, followActive: followActive));
    });

    _ackSub = _mavlink.commandAckStream.listen((r) {
      emit(state.copyWith(isCommandPending: false));
      Color color = r.accepted ? AppColors.green : AppColors.red;
      IconData icon = r.accepted ? Icons.check_circle_outline : Icons.error_outline;
      if (r.result == 3) {
        color = AppColors.amber;
        icon = Icons.timer_off;
      }
      emitMessage('${r.label}: ${r.resultText}', icon, color);
    });

    // Komut gonderilmeden yerel olarak reddedildiyse (araç tanınmadı, soket
    // kapalı, irtifa referansı yok) ACK hiç gelmez; kilidi burada acmazsak
    // "onceki komutun yaniti bekleniyor" durumu kalici olur.
    _mavErrorSub = _mavlink.errorStream.listen((msg) {
      emit(state.copyWith(isCommandPending: false));
      emitMessage(msg, Icons.error_outline, AppColors.red);
    });

    _followWarnSub = _follow.warningStream.listen((msg) {
      HapticFeedback.heavyImpact();
      emitMessage(msg, Icons.warning_amber, AppColors.amber);
    });
  }

  Future<void> _initVideo() async {
    _video.setTarget(state.ip);
    final ok = await _video.start();
    if (!ok) {
      emitMessage(_video.lastError ?? 'Video soketi acilamadi', Icons.videocam_off, AppColors.red);
    }
    _videoSub = _video.frameStream.listen((f) {
      emit(state.copyWith(currentFrame: f, videoFrameSeq: state.videoFrameSeq + 1));
    });
    _videoConnSub = _video.connectionStream.listen((v) {
      emit(state.copyWith(videoConnected: v));
    });
  }

  void _initTelemetry() {
    _telemetry.start();
    
    _flightTimerSub = _flightTimer.elapsedStream.listen((d) {
      emit(state.copyWith(flightTime: d));
    });

    bool batteryWarningShown = false;
    _telemetrySub = _telemetry.telemetryStream.listen((t) {
      _flightTimer.updateArmState(t.isArmed);
      emit(state.copyWith(droneTelemetry: t));
      
      if (t.batteryPercent >= 0 && t.batteryPercent < 20 && !batteryWarningShown) {
        batteryWarningShown = true;
        HapticFeedback.heavyImpact();
        emitMessage('KRİTİK BATARYA: %${t.batteryPercent}', Icons.battery_alert, AppColors.red);
      } else if (t.batteryPercent >= 20) {
        batteryWarningShown = false;
      }
    });
  }

  void emitMessage(String text, IconData icon, Color color) {
    emit(state.copyWith(
      snackBarMessage: SnackBarMessage(
        text: text,
        icon: icon,
        color: color,
        timestamp: DateTime.now().millisecondsSinceEpoch,
      ),
    ));
  }

  void setMapFullscreen(bool isFullscreen) {
    emit(state.copyWith(mapFullscreen: isFullscreen));
  }

  Future<void> saveSettings(String ip, String portStr) async {
    final port = int.tryParse(portStr) ?? 14540;
    await _settings.save(ip: ip, port: port);
    _mavlink.setTarget(ip, port);
    _video.setTarget(ip);
    emit(state.copyWith(ip: ip, port: port));
    emitMessage('Hedef güncellendi ($ip:$port)', Icons.check_circle, AppColors.green);
  }

  Future<void> saveFlightSettings(FlightSettings fs) async {
    await _settings.saveFlightSettings(fs);
    _follow.applySettings(fs);
    emit(state.copyWith(flightSettings: fs));
    emitMessage('Uçuş ayarları kaydedildi', Icons.check_circle, AppColors.green);
  }

  bool requireConnection() {
    if (!state.isConnected) {
      emitMessage('Drone bağlantısı yok!', Icons.link_off, AppColors.red);
      return false;
    }
    if (state.isCommandPending) {
      emitMessage('Önceki komutun yanıtı bekleniyor...', Icons.hourglass_empty, AppColors.amber);
      return false;
    }
    return true;
  }

  void toggleFollow() {
    if (!state.isConnected && !state.followActive) {
      emitMessage('Önce drone bağlantısı kurulmalı!', Icons.link_off, AppColors.red);
      return;
    }
    if (state.lat == 0.0 || state.lon == 0.0) {
      emitMessage('GPS fix bekleniyor...', Icons.gps_off, AppColors.amber);
      return;
    }
    final newActive = !state.followActive;

    // Follow Me yalnızca havadaki, ARM bir araçta başlatılabilir. Engel varsa
    // durumu hic degistirmeden sebebini goster: aksi halde arayuz "aktif"
    // gorunurken servis calismiyor olurdu.
    if (newActive) {
      final blocked = _follow.startBlockReason();
      if (blocked != null) {
        HapticFeedback.heavyImpact();
        emitMessage(blocked, Icons.flight_land, AppColors.amber);
        return;
      }
    }

    HapticFeedback.mediumImpact();
    emit(state.copyWith(followActive: newActive));
    if (newActive) {
      _follow.start();
      emitMessage('FOLLOW ME AKTİF', Icons.person_pin_circle, AppColors.cyan);
    } else {
      _follow.stop();
      emitMessage('FOLLOW ME PASİF', Icons.person_pin_circle_outlined, AppColors.grey);
    }
  }

  void sendArmDisarm(bool arm) {
    if (!requireConnection()) return;
    HapticFeedback.heavyImpact();
    emit(state.copyWith(isCommandPending: true));
    _mavlink.sendArmDisarm(arm);
    emitMessage(arm ? 'ARM gönderiliyor...' : 'DISARM gönderiliyor...', Icons.hourglass_top, AppColors.amber);
  }

  /// Follow Me döngüsünü araca komut göndermeden durdurur.
  ///
  /// Follow Me dışındaki her uçuş komutundan önce çağrılır. Önceden yalnızca
  /// [MainState.followActive] false yapılıyordu; [FollowService] ise arka
  /// planda çalışmaya devam edip saniyede bir REPOSITION/FOLLOW_TARGET
  /// göndererek kullanıcının az önce verdiği komutu eziyordu.
  void _cancelFollow() {
    _follow.cancel();
  }

  void sendHold() {
    if (!requireConnection()) return;
    HapticFeedback.heavyImpact();
    _cancelFollow();
    emit(state.copyWith(followActive: false, isCommandPending: true));
    _mavlink.sendHold();
    emitMessage('HOLD komutu gönderildi — yanıt bekleniyor...', Icons.hourglass_top, AppColors.amber);
  }

  void sendLand() {
    if (!requireConnection()) return;
    HapticFeedback.heavyImpact();
    _cancelFollow();
    emit(state.copyWith(followActive: false, isCommandPending: true));
    _mavlink.sendLand();
    emitMessage('LAND komutu gönderildi — yanıt bekleniyor...', Icons.hourglass_top, AppColors.amber);
  }

  /// PX4'ün orbit görevini kabul edebilmesi için gereken en küçük yarıçap.
  ///
  /// PX4'te ORBIT_RADIUS_MIN 1 m'dir ama bu değer, aracın seyir hızında
  /// dönebilmesi için gereken merkezcil ivmeyi karşılamaz; komut ya reddedilir
  /// ya da araç yarıçapı tutturamayıp hedef etrafında savrulur. QGC de harita
  /// üzerindeki orbit çemberini bu ölçeklerin altına indirtmez.
  static const double minOrbitRadiusM = 10.0;

  void sendOrbit(double radius) {
    if (!requireConnection()) return;

    final effectiveRadius = radius < minOrbitRadiusM ? minOrbitRadiusM : radius;
    if (effectiveRadius != radius) {
      emitMessage(
        'Orbit yarıçapı en az ${minOrbitRadiusM.toStringAsFixed(0)} m olmalı — '
        '${effectiveRadius.toStringAsFixed(0)} m kullanılıyor.',
        Icons.info_outline,
        AppColors.amber,
      );
    }

    HapticFeedback.heavyImpact();
    _cancelFollow();
    emit(state.copyWith(followActive: false, isCommandPending: true));
    _mavlink.sendOrbit(radius: effectiveRadius);
    emitMessage('ORBİT komutu gönderildi (${effectiveRadius.toStringAsFixed(0)}m) — yanıt bekleniyor...', Icons.hourglass_top, AppColors.amber);
  }

  void sendStabilize() {
    if (!requireConnection()) return;
    HapticFeedback.heavyImpact();
    _cancelFollow();
    emit(state.copyWith(followActive: false, isCommandPending: true));
    _mavlink.sendStabilize();
    emitMessage('STABİLİZE komutu gönderildi — yanıt bekleniyor...', Icons.hourglass_top, AppColors.amber);
  }

  void sendTakeoff(double alt) {
    if (!requireConnection()) return;
    HapticFeedback.heavyImpact();
    emit(state.copyWith(isCommandPending: true));
    _mavlink.sendTakeoff(alt);
    emitMessage('TAKEOFF komutu gönderildi (${alt.toStringAsFixed(0)}m) — yanıt bekleniyor...', Icons.hourglass_top, AppColors.amber);
  }

  void sendRtl() {
    if (!requireConnection()) return;
    HapticFeedback.heavyImpact();
    _cancelFollow();
    emit(state.copyWith(followActive: false, isCommandPending: true));
    _mavlink.sendRtl();
    emitMessage('RTL komutu gönderildi — yanıt bekleniyor...', Icons.hourglass_top, AppColors.amber);
  }

  void sendTransition(bool toMulticopter) {
    if (!requireConnection()) return;
    HapticFeedback.heavyImpact();
    emit(state.copyWith(isCommandPending: true));
    _mavlink.sendVtolTransition(toMulticopter: toMulticopter);
    final modeStr = toMulticopter ? 'MULTICOPTER' : 'SABİT KANAT';
    emitMessage('$modeStr geçiş komutu gönderildi...', Icons.hourglass_top, AppColors.cyan);
  }

  /// Görevi başlatır: PX4 MISSION moduna geçer, mod ONAYLANIRSA ARM eder.
  ///
  /// ARM'ı [MavlinkService] mod ACK'ini bekleyerek gönderir (QGC startMission
  /// akışı). Motorlar çalışacağı için çağıran taraf önce uçuş öncesi kontrol
  /// listesini göstermelidir.
  void sendMissionStart() {
    if (!requireConnection()) return;
    HapticFeedback.heavyImpact();
    _cancelFollow();
    emit(state.copyWith(followActive: false, isCommandPending: true));
    _mavlink.sendMissionStart();
    emitMessage('GÖREV modu gönderildi — onaylanırsa ARM edilecek...', Icons.hourglass_top, AppColors.amber);
  }

  @override
  Future<void> close() {
    _connSub?.cancel();
    _followSub?.cancel();
    _ackSub?.cancel();
    _videoSub?.cancel();
    _videoConnSub?.cancel();
    _telemetrySub?.cancel();
    _flightTimerSub?.cancel();
    _mavErrorSub?.cancel();
    _followWarnSub?.cancel();

    _location.stop();
    // VideoService bu cubit'e ait, kapatilabilir.
    _video.dispose();
    // TelemetryService bir singleton: dispose edilirse stream'i kalici olarak
    // kapanir ve ekran yeniden acildiginda telemetri bir daha akmaz.
    _telemetry.stop();
    _flightTimer.dispose();
    
    return super.close();
  }
}
