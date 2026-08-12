import 'package:equatable/equatable.dart';

/// Drone'dan gelen telemetri verilerini tutan değişmez veri sınıfı.
/// TelemetryService tarafından üretilir, UI katmanı tarafından okunur.
///
/// Equatable: MainState'in props'unda yer aldigi icin deger esitligi sart.
/// Aksi halde her telemetri emit'i (2 Hz) veri hic degismese bile tum
/// ekrani yeniden cizdirirdi.
class DroneTelemetry extends Equatable {
  final double batteryVoltage;   // Volt
  final int    batteryPercent;   // 0-100 (-1 = bilinmiyor)
  final double batteryCurrent;   // Amper
  final int    throttle;         // % (0-100)
  final double groundSpeed;     // m/s
  final double altitude;        // metre (MSL)
  final double relativeAlt;     // metre (AGL — kalkış noktasına göre)
  final double distanceToGcs;   // metre (GCS-drone arası)
  final int    satelliteCount;  // GPS uydu sayısı
  final int    gpsFixType;      // 0=No, 2=2D, 3=3D, 4=DGPS, 5=RTK
  final String flightMode;      // İnsan-okunur uçuş modu
  final double heading;         // derece (0-360)
  final bool   isArmed;         // Motor silah durumu
  final int    vtolState;       // 0=Bilinmiyor, 1=Transition, 3=MC, 4=FW

  const DroneTelemetry({
    this.batteryVoltage = 0.0,
    this.batteryPercent = -1,
    this.batteryCurrent = 0.0,
    this.throttle       = 0,
    this.groundSpeed    = 0.0,
    this.altitude       = 0.0,
    this.relativeAlt    = 0.0,
    this.distanceToGcs  = 0.0,
    this.satelliteCount = 0,
    this.gpsFixType     = 0,
    this.flightMode     = 'BİLİNMİYOR',
    this.heading        = 0.0,
    this.isArmed        = false,
    this.vtolState      = 0,
  });

  /// Sadece değişen alanlarla yeni kopya oluşturur.
  DroneTelemetry copyWith({
    double? batteryVoltage,
    int?    batteryPercent,
    double? batteryCurrent,
    int?    throttle,
    double? groundSpeed,
    double? altitude,
    double? relativeAlt,
    double? distanceToGcs,
    int?    satelliteCount,
    int?    gpsFixType,
    String? flightMode,
    double? heading,
    bool?   isArmed,
    int?    vtolState,
  }) {
    return DroneTelemetry(
      batteryVoltage: batteryVoltage ?? this.batteryVoltage,
      batteryPercent: batteryPercent ?? this.batteryPercent,
      batteryCurrent: batteryCurrent ?? this.batteryCurrent,
      throttle:       throttle       ?? this.throttle,
      groundSpeed:    groundSpeed    ?? this.groundSpeed,
      altitude:       altitude       ?? this.altitude,
      relativeAlt:    relativeAlt    ?? this.relativeAlt,
      distanceToGcs:  distanceToGcs  ?? this.distanceToGcs,
      satelliteCount: satelliteCount ?? this.satelliteCount,
      gpsFixType:     gpsFixType     ?? this.gpsFixType,
      flightMode:     flightMode     ?? this.flightMode,
      heading:        heading        ?? this.heading,
      isArmed:        isArmed        ?? this.isArmed,
      vtolState:      vtolState      ?? this.vtolState,
    );
  }

  @override
  List<Object?> get props => [
        batteryVoltage,
        batteryPercent,
        batteryCurrent,
        throttle,
        groundSpeed,
        altitude,
        relativeAlt,
        distanceToGcs,
        satelliteCount,
        gpsFixType,
        flightMode,
        heading,
        isArmed,
        vtolState,
      ];

  /// GPS fix kalitesini insan-okunur metin olarak döndürür.
  String get gpsFixLabel {
    switch (gpsFixType) {
      case 0:  return 'YOK';
      case 1:  return 'YOK';
      case 2:  return '2D';
      case 3:  return '3D';
      case 4:  return 'DGPS';
      case 5:  return 'RTK Float';
      case 6:  return 'RTK Fix';
      default: return '?';
    }
  }
}
