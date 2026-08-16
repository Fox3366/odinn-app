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

  // ─── FOLLOW_TARGET.est_capabilities bit konumları ─────────────────────────
  //
  // MAVLink spec: "bit positions for tracker reporting capabilities
  // (POS = 0, VEL = 1, ACCEL = 2, ATT + RATES = 3)". QGC bunlara HEADING = 4'ü
  // ekler (FollowMe::MotionCapability).
  //
  // Bu sabitler isimlendirildi çünkü heading biti önceden `1 << 2` yazılmıştı:
  // bit 2 ACCEL'dir; araca "ivme verilerim geçerli" denip ivme alanı sıfır
  // gönderiliyordu ve heading hiç bildirilmiyordu.

  /// Konum bildiriliyor.
  static const int estCapPos = 0;

  /// Hız bildiriliyor.
  static const int estCapVel = 1;

  /// İvme bildiriliyor — bu uygulama ivme üretmediği için hiç set edilmez.
  static const int estCapAccel = 2;

  /// Yönelme + açısal hız bildiriliyor — attitude_q doldurulmadığı için
  /// hiç set edilmez.
  static const int estCapAttRates = 3;

  /// Yönelme (heading) bildiriliyor.
  static const int estCapHeading = 4;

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

  /// Follow moduna geçiş talebinin gönderildiği an.
  ///
  /// Araç modu BİLDİRENE kadar talep periyodik olarak tekrarlanır; bu süre
  /// içinde de FOLLOW_TARGET akışı sürer (PX4'ün kestiricisi moda girmeden
  /// önce örnek toplamış olur).
  DateTime? _followModeRequestedAt;

  /// Follow modu talebi bu süre içinde araç tarafından onaylanmazsa vazgeçilir.
  static const Duration _followModeTimeout = Duration(seconds: 15);

  /// Follow modu talebinin tekrar gönderilme aralığı.
  static const Duration _followModeRetryInterval = Duration(seconds: 3);

  DateTime? _lastFollowModeRequestSentAt;

  Timer? _timer;
  StreamSubscription? _ackSub;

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

  /// Follow Me başlatılabilir mi? Başlatılamıyorsa sebebi döner, uygunsa null.
  ///
  /// Yerdeki bir araca Follow Me başlatmak, tailsitter'da kullanıcı uzaktaysa
  /// doğrudan SABİT KANADA GEÇİŞ komutu gönderilmesi demekti — araç yerde
  /// dururken. Önceki tek kontrol "heartbeat geldi mi" idi.
  String? startBlockReason() {
    if (_mavlink.droneSystemId == null) {
      return 'Araç henüz tanınmadı — Follow Me başlatılamaz.';
    }
    if (!_mavlink.isArmed) {
      return 'Araç ARM değil — Follow Me yalnızca havadayken başlatılabilir.';
    }
    if (_mavlink.isOnGround) {
      return 'Araç yerde — önce kalkış yapın, sonra Follow Me başlatın.';
    }
    return null;
  }

  void start() {
    final blocked = startBlockReason();
    if (blocked != null) {
      debugPrint('Follow baslatilamadi: $blocked');
      if (!_warningCtrl.isClosed) _warningCtrl.add(blocked);
      return;
    }
    _active              = true;
    _transitioning       = false;
    _transitionStartedAt = null;
    _transitionAttempts  = 0;
    _isFwSent            = false;
    _lastSentLat         = 0.0;
    _lastSentLon         = 0.0;
    _followModeRequestedAt = null;
    _listenForTransitionAck();
    _setState(FollowState.approaching);
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_active) _tick();
    });
  }

  /// VTOL geçiş komutunun COMMAND_ACK'ini dinler.
  ///
  /// Önceden geçiş reddedilse bile 30 saniyelik zaman aşımı doluncaya kadar
  /// bekleniyordu. Artık ret anında tepki verilir.
  void _listenForTransitionAck() {
    _ackSub?.cancel();
    _ackSub = _mavlink.commandAckStream.listen((r) {
      if (!_active || r.command != 3000 || !_transitioning) return;
      if (r.accepted) return;
      debugPrint('VTOL gecis komutu reddedildi (${r.resultText}).');
      _transitioning       = false;
      _transitionStartedAt = null;
      if (_transitionAttempts >= _maxTransitionAttempts) {
        _abort('VTOL geçişi araç tarafından reddedildi (${r.resultText}). Follow Me durduruldu.');
      } else {
        _isFwSent = false;
        _setState(FollowState.approaching);
      }
    });
  }

  /// Follow Me'yi durdurur ve aracı bulunduğu yerde bekletir.
  ///
  /// Kullanıcı Follow Me'yi elle kapattığında kullanılır: aksi halde araç son
  /// gönderilen hedefe gitmeye devam eder.
  void stop() {
    cancel();
    _mavlink.sendHold();
  }

  /// Follow Me döngüsünü araca hiçbir komut göndermeden durdurur.
  ///
  /// ORBIT, LAND, RTL gibi başka bir komut gönderilmeden ÖNCE çağrılır.
  /// [stop] burada kullanılamaz: göndereceği HOLD, hemen ardından gelen asıl
  /// komutla yarışır. Bu çağrı olmadan Follow Me zamanlayıcısı arka planda
  /// çalışmaya devam edip saniyede bir REPOSITION/FOLLOW_TARGET göndererek
  /// kullanıcının komutunu eziyordu — UI'da Follow kapalı görünse bile.
  void cancel() {
    _active              = false;
    _transitioning       = false;
    _transitionStartedAt = null;
    _followModeRequestedAt = null;
    _lastFollowModeRequestSentAt = null;
    _timer?.cancel();
    _ackSub?.cancel();
    _ackSub = null;
    _setState(FollowState.idle);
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
        _enterFollowing();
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
      _enterFollowing();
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

  /// Takip safhasına girer: ÖNCE hedef akışını başlatır, SONRA modu ister.
  ///
  /// Sıra önemli. PX4'ün follow-target kestiricisi moda girmeden önce birkaç
  /// örnek görmüş olmalı; ayrıca akış kesilirse PX4 emniyete geçer. Önceden
  /// önce mod komut ediliyor, ilk paket bir sonraki 1 Hz tick'te (1 s'ye kadar
  /// sonra) gidiyordu.
  void _enterFollowing() {
    _setState(FollowState.following);
    _sendFollowTargetPacket();
    _requestFollowMode();
    _followModeRequestedAt = DateTime.now();
  }

  void _requestFollowMode() {
    _mavlink.sendFollowMode();
    _lastFollowModeRequestSentAt = DateTime.now();
  }

  void _handleFollowing(double dist) {
    // Akış her koşulda sürer — araç modu henüz bildirmemiş olsa bile.
    _sendFollowTargetPacket();

    // QGC (FollowMe::_isFollowFlightMode) hedef akışını yalnızca aracın
    // BİLDİRDİĞİ mod Follow olduğunda yayınlar; modu komut edip varsaymaz.
    // Burada durum makinesini koruyoruz ama aynı ilkeyi uyguluyoruz: araç
    // modu doğrulayana kadar talep tekrarlanır, doğrulanmazsa vazgeçilir.
    //
    // Önceden mod komutu gönderilip durum doğrudan "following" yapılıyordu;
    // mod reddedilirse arayüz "takip ediyor" derken araç son REPOSITION
    // hedefine gitmeye devam ediyordu.
    if (!_mavlink.isInFollowMode) {
      final requestedAt = _followModeRequestedAt;
      if (requestedAt != null &&
          DateTime.now().difference(requestedAt) > _followModeTimeout) {
        _abort('Araç Follow moduna geçmedi (${_followModeTimeout.inSeconds} sn). Follow Me durduruldu.');
        return;
      }
      final lastSent = _lastFollowModeRequestSentAt;
      if (lastSent == null ||
          DateTime.now().difference(lastSent) > _followModeRetryInterval) {
        debugPrint('Arac henuz Follow modunu bildirmedi, mod talebi tekrarlaniyor.');
        _requestFollowMode();
      }
      return;
    }

    // Mod doğrulandı; bundan sonra yalnızca akış sürer.
    _followModeRequestedAt = null;

    if (dist > thresholdFarM * 1.5) {
      debugPrint('Mesafe cok artti, approaching moduna donuluyor...');
      _mavlink.sendHold();
      _isFwSent = false;
      _setState(FollowState.approaching);
    }
  }

  /// Tek bir FOLLOW_TARGET paketi yayınlar.
  void _sendFollowTargetPacket() {
    // QGC Mantığı (FollowMe::_sendGCSMotionReport): vx, vy hesapla
    double vx = 0.0;
    double vy = 0.0;
    int estCap = 1 << estCapPos;

    if (_gcsSpeed > 0.0) {
      estCap |= (1 << estCapVel);
      final dirRad = _gcsHeading * (math.pi / 180.0);
      vx = math.cos(dirRad) * _gcsSpeed;
      vy = math.sin(dirRad) * _gcsSpeed;
    }

    if (_gcsHeading >= 0.0 && _gcsHeading.isFinite) {
      estCap |= (1 << estCapHeading);
    }

    // İRTİFA POLİTİKASI
    //
    // İstenen davranış: araç takip sırasında BULUNDUĞU İRTİFAYI korusun,
    // telefonun GPS irtifasını takip etmesin. Telefon GPS'inin dikey hatası
    // iyi koşulda bile birkaç metre; kötü bir okuma aracı yere indirebilir.
    //
    // Bu davranış ARAÇ TARAFINDAN sağlanır: PX4 parametresi
    //   FLW_TGT_ALT_M = 0  ("2D Tracking: irtifayı home'a göre sabit tut,
    //                        yalnızca XY konumunu takip et")  ← PX4 varsayılanı
    // Bu modda PX4 FOLLOW_TARGET.alt alanını hiç kullanmaz. PX4'ün kendi
    // dokümantasyonu da 3D takip (değer 2) için "GPS irtifa sapması bunu
    // genelde kullanışsız kılar" uyarısını yapar.
    //
    // Alana ne yazıyoruz: protokol burada HEDEFİN irtifasını ister, o yüzden
    // telefonunki güvenilirse onu gönderiyoruz. Güvenilir değilse aracın kendi
    // irtifasını gönderiyoruz — FLW_TGT_ALT_M yanlışlıkla 2 yapılmış olsa bile
    // araç hatalı bir irtifaya inmek yerine bulunduğu yükseklikte kalır.
    final double targetAlt =
        _hasTrustworthyGcsAlt ? _gcsAlt : _mavlink.droneAltAmsl;

    _mavlink.sendFollowTarget(
      lat: _gcsLat,
      lon: _gcsLon,
      alt: targetAlt,
      vel: [vx, vy, 0.0],
      // FOLLOW_TARGET.position_cov spec'te "eph epv" olarak tanımlıdır ve
      // QGC yalnızca [0] = eph ile [2] = epv doldurur; [1] kullanılmaz.
      posCov: [_gcsAccH, 0.0, _gcsAccV],
      estCapabilities: estCap,
    );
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
    _ackSub?.cancel();
    _stateCtrl.close();
    _warningCtrl.close();
  }
}
