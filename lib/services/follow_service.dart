import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import '../core/geo_utils.dart';
import '../models/follow_state.dart';
import '../models/flight_settings.dart';
import 'mavlink_service.dart';

/// Follow Me uçuş mantığını yönetir.
/// MavlinkService'e bağımlıdır, UI'a bağımlı değildir.
class FollowService {
  static final FollowService _instance = FollowService._internal();
  factory FollowService() => _instance;
  FollowService._internal();

  final _mavlink = MavlinkService();

  /// MC geçişi bu süre içinde tamamlanmazsa geçiş başarısız sayılır.
  static const Duration _transitionTimeout = Duration(seconds: 30);

  /// Bu kadar başarısız geçiş denemesinden sonra Follow Me tamamen durdurulur.
  static const int _maxTransitionAttempts = 2;

  /// Telefonun dikey hassasiyeti bu değerden kötüyse irtifası kullanılmaz.
  static const double _maxAcceptableVAccM = 30.0;

  /// Takip irtifası ne kadar düşük ayarlanırsa ayarlansın uygulanan taban.
  static const double _minFollowAltM = 10.0;

  double thresholdFarM  = 300.0;
  double thresholdNearM = 150.0;
  double _followAlt     = 30.0;

  /// FlightSettings'ten gelen değerleri uygular.
  void applySettings(FlightSettings s) {
    thresholdNearM = s.followDistanceNear;
    thresholdFarM  = s.followDistanceFar;
    _followAlt     = s.followAltitude;
  }

  // GCS (telefon) konumu — LocationService callback'i tarafından güncellenir
  double _gcsLat = 0.0;
  double _gcsLon = 0.0;
  double _gcsAlt = 0.0; // AMSL irtifa
  double _gcsHeading = 0.0;
  double _gcsSpeed = 0.0;
  double _gcsAccH = 0.0; // Yatay hassasiyet
  double _gcsAccV = 0.0; // Dikey hassasiyet

  FollowState _state      = FollowState.idle;
  bool        _active     = false;
  bool        _transitioning = false;
  DateTime?   _transitionStartedAt;
  int         _transitionAttempts = 0;

  // Spam önleme
  double _lastSentLat = 0.0;
  double _lastSentLon = 0.0;
  bool   _isFwSent    = false;

  Timer? _timer;

  final _stateCtrl = StreamController<FollowState>.broadcast();
  Stream<FollowState> get stateStream   => _stateCtrl.stream;
  FollowState         get currentState  => _state;

  /// Follow Me kendini durdurduğunda (ör. geçiş tamamlanamadı) sebebi UI'a bildirir.
  final _warningCtrl = StreamController<String>.broadcast();
  Stream<String> get warningStream => _warningCtrl.stream;

  /// Ana ekrandan GPS güncellemesi alır.
  void updateGcsPosition(Position p) {
    _gcsLat = p.latitude;
    _gcsLon = p.longitude;
    _gcsAlt = p.altitude;
    _gcsHeading = p.heading; // 0.0 - 359.9
    _gcsSpeed = p.speed; // m/s
    _gcsAccH = p.accuracy;
    _gcsAccV = p.altitudeAccuracy;
  }

  /// Aracın VTOL olup olmadığı. PX4, saf multikopter ve saf sabit kanatta
  /// EXTENDED_SYS_STATE.vtol_state = 0 (UNDEFINED) bildirir.
  bool get _isVtol => _mavlink.vtolState != 0;

  /// Telefonun bildirdiği irtifa güvenilir mi?
  ///
  /// Android dikey hassasiyeti bilmiyorsa 0.0 döndürür; bu durumda telefonun
  /// irtifasına güvenmeyiz.
  bool get _hasTrustworthyGcsAlt =>
      _gcsAlt != 0.0 &&
      _gcsAlt.isFinite &&
      _gcsAccV.isFinite &&
      _gcsAccV > 0.0 &&
      _gcsAccV < _maxAcceptableVAccM;

  /// Yaklaşma safhasında İHA'nın gitmesi gereken AMSL irtifa.
  ///
  /// Telefonun irtifası güvenilirse kullanıcının ayarladığı takip irtifası
  /// telefonun üzerine eklenir. Güvenilir değilse İHA kendi irtifasını korur —
  /// hatalı bir GPS irtifasıyla alçalmasındansa mevcut irtifada kalması
  /// güvenlidir.
  double _approachAltAmsl() {
    if (_hasTrustworthyGcsAlt) {
      return _gcsAlt + math.max(_followAlt, _minFollowAltM);
    }
    debugPrint('GPS irtifasi guvenilmez (+-${_gcsAccV.toStringAsFixed(1)}m) - IHA mevcut irtifasini koruyor.');
    return _mavlink.droneAltAmsl;
  }

  void start() {
    if (_mavlink.droneSystemId == null) {
      debugPrint('Drone bagli degil, Follow baslatilamaz.');
      return;
    }
    _active              = true;
    _transitioning       = false;
    _transitionStartedAt = null;
    _transitionAttempts  = 0;
    _isFwSent            = false;
    _lastSentLat         = 0.0;
    _lastSentLon         = 0.0;
    _setState(FollowState.approaching);
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_active) _tick();
    });
  }

  void stop() {
    _active              = false;
    _transitioning       = false;
    _transitionStartedAt = null;
    _timer?.cancel();
    _setState(FollowState.idle);
    _mavlink.sendHold();
  }

  /// Follow Me'yi durdurur ve sebebini UI'a bildirir.
  void _abort(String reason) {
    debugPrint('Follow Me durduruldu: $reason');
    if (!_warningCtrl.isClosed) _warningCtrl.add(reason);
    stop();
  }

  void _tick() {
    if (_transitioning) {
      if (_mavlink.vtolState == 3) { // 3: MC
        debugPrint('MC gecisi tamamlandi, Follow modu baslatiliyor.');
        _transitioning       = false;
        _transitionStartedAt = null;
        _transitionAttempts  = 0;
        _setState(FollowState.following);
        _mavlink.sendFollowMode();
        return;
      }

      // Geçiş hiç tamamlanmazsa (araç VTOL değil, geçiş reddedildi ya da
      // telemetri koptu) burada sonsuza kadar beklenmemeli.
      final startedAt = _transitionStartedAt;
      if (startedAt != null &&
          DateTime.now().difference(startedAt) > _transitionTimeout) {
        _transitioning       = false;
        _transitionStartedAt = null;
        if (_transitionAttempts >= _maxTransitionAttempts) {
          _abort('MC gecisi $_transitionAttempts denemede tamamlanamadi. Follow Me durduruldu.');
        } else {
          debugPrint('MC gecisi zaman asimina ugradi, yaklasma safhasina donuluyor.');
          _isFwSent = false;
          _setState(FollowState.approaching);
        }
        return;
      }

      debugPrint('Gecis devam ediyor, bekleniyor (vtolState=${_mavlink.vtolState})');
      return;
    }

    if (_gcsLat == 0.0 || _gcsLon == 0.0 ||
        _mavlink.droneLat == 0.0 || _mavlink.droneLon == 0.0) {
      debugPrint('GPS fix bekleniyor...');
      return;
    }

    final dist = haversineMeters(_gcsLat, _gcsLon, _mavlink.droneLat, _mavlink.droneLon);
    debugPrint('Mesafe: ${dist.toStringAsFixed(1)}m | Safha: $_state');

    switch (_state) {
      case FollowState.approaching:
        _handleApproaching(dist);
        break;
      case FollowState.following:
        _handleFollowing(dist);
        break;
      default:
        break;
    }
  }

  void _handleApproaching(double dist) {
    if (dist > thresholdFarM) {
      // Uzak: sabit kanatlı olarak yönlendirmeye git (yalnızca VTOL araçta)
      if (_isVtol && !_isFwSent) {
        _mavlink.sendVtolTransition(toMulticopter: false);
        _isFwSent = true;
      }
      _sendRepositionIfMoved(50.0);
    } else if (dist > thresholdNearM) {
      // Orta mesafe: yeniden konumlandır
      _isFwSent = false;
      _sendRepositionIfMoved(5.0);
    } else if (!_isVtol) {
      // VTOL olmayan araçta geçiş diye bir şey yok, doğrudan follow moduna geç.
      debugPrint('Kritik mesafe, arac VTOL degil: dogrudan Follow moduna geciliyor.');
      _setState(FollowState.following);
      _mavlink.sendFollowMode();
    } else {
      // Kritik mesafe: multicopter moduna geç, ardından follow modu etkinleştir
      debugPrint('Kritik mesafe (<${thresholdNearM}m): MC transition baslatiliyor...');
      _transitioning       = true;
      _transitionStartedAt = DateTime.now();
      _transitionAttempts++;
      _setState(FollowState.transitioning);
      _mavlink.sendVtolTransition(toMulticopter: true);
    }
  }

  void _handleFollowing(double dist) {
    // QGC Mantığı: vx, vy hesapla
    double vx = 0.0;
    double vy = 0.0;
    int estCap = 1; // 1 << 0 (POS)

    if (_gcsSpeed > 0.0) {
      estCap |= (1 << 1); // 1 << 1 (VEL)
      final dirRad = _gcsHeading * (math.pi / 180.0);
      vx = math.cos(dirRad) * _gcsSpeed;
      vy = math.sin(dirRad) * _gcsSpeed;
    }

    if (_gcsHeading >= 0.0 && _gcsHeading.isFinite) {
      estCap |= (1 << 2); // 1 << 2 (HEADING)
    }

    // NOT: FOLLOW_TARGET.alt hedefin (telefonun) irtifasıdır, İHA'nın değil.
    // İHA'nın hedefin kaç metre üstünde uçacağını PX4 kendi FLW_TGT_HT
    // parametresiyle belirler. Bu yüzden uygulamadaki takip irtifası ayarı
    // yaklaşma safhasındaki DO_REPOSITION komutuna uygulanır; burada İHA'nın
    // kendi irtifası gönderilerek mevcut yükseklik korunur.
    _mavlink.sendFollowTarget(
      lat: _gcsLat,
      lon: _gcsLon,
      alt: _mavlink.droneAltAmsl,
      vel: [vx, vy, 0.0],
      posCov: [_gcsAccH, _gcsAccH, _gcsAccV],
      estCapabilities: estCap,
    );

    if (dist > thresholdFarM * 1.5) {
      debugPrint('Mesafe cok artti, approaching moduna donuluyor...');
      _mavlink.sendHold();
      _isFwSent = false;
      _setState(FollowState.approaching);
    }
  }

  void _sendRepositionIfMoved(double moveThreshold) {
    // Konum moveThreshold metreden fazla değiştiyse yeni Reposition gönder (spam önleme)
    if (_lastSentLat == 0.0 ||
        haversineMeters(_lastSentLat, _lastSentLon, _gcsLat, _gcsLon) > moveThreshold) {
      _mavlink.sendReposition(_gcsLat, _gcsLon, _approachAltAmsl());
      _lastSentLat = _gcsLat;
      _lastSentLon = _gcsLon;
    }
  }

  void _setState(FollowState s) {
    _state = s;
    if (!_stateCtrl.isClosed) _stateCtrl.add(s);
  }

  void dispose() {
    _timer?.cancel();
    _stateCtrl.close();
    _warningCtrl.close();
  }
}
