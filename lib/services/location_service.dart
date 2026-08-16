import 'dart:async';
import 'dart:io' show Platform;
import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:permission_handler/permission_handler.dart';

/// GPS izni isteme ve konum stream yönetiminden sorumludur.
/// Konum güncellemelerini callback ile dışarı iletir.
class LocationService {
  static final LocationService _instance = LocationService._internal();
  factory LocationService() => _instance;
  LocationService._internal();

  StreamSubscription<Position>? _sub;

  /// İzinleri kontrol eder. Eksik izin varsa [onWarning] çağrılır.
  Future<void> requestPermissions({
    required void Function(String message) onWarning,
  }) async {
    final statuses = await [Permission.location].request();
    if (statuses[Permission.location]!.isPermanentlyDenied) {
      onWarning('⚠️ Konum izni kalıcı reddedildi! Lütfen ayarlardan açın.');
      await openAppSettings();
      return;
    }
    if (statuses[Permission.location]!.isDenied) {
      onWarning('⚠️ Konum izni verilmedi!');
      return;
    }
    final bg = await Permission.locationAlways.status;
    if (bg.isDenied) {
      final r = await Permission.locationAlways.request();
      if (r.isDenied || r.isPermanentlyDenied) {
        onWarning('Arka plan konum izni yok — Follow Me arka planda çalışmaz!');
      }
    }

    // Android 13+ (API 33) bildirim izni.
    //
    // Ön plan konum servisi kalıcı bir bildirim gösterir; bu izin verilmezse
    // bildirim kullanıcıya görünmez. Servis yine de çalışır, bu yüzden izin
    // reddi Follow Me'yi engellemez — yalnızca uyarılır.
    if (!kIsWeb && Platform.isAndroid) {
      final notif = await Permission.notification.status;
      if (notif.isDenied) {
        final r = await Permission.notification.request();
        if (r.isDenied || r.isPermanentlyDenied) {
          onWarning('Bildirim izni yok — konum servisi bildirimi görünmeyecek.');
        }
      }
    }
  }

  /// Platforma göre konum ayarlarını üretir.
  ///
  /// Android'de kalıcı bir ön plan (foreground) bildirimi açılır: bu olmadan
  /// ekran kapandığında sistem GPS akışını kısar ve Follow Me hedefi kaybeder.
  /// [useMSLAltitude] ile irtifa WGS84 elipsoid yüksekliği yerine deniz
  /// seviyesinden (AMSL) verilir — İHA da AMSL bildirdiği için ikisi
  /// karşılaştırılabilir olur.
  LocationSettings _buildSettings() {
    if (!kIsWeb && Platform.isAndroid) {
      return AndroidSettings(
        accuracy: LocationAccuracy.high,
        distanceFilter: 1,
        useMSLAltitude: true,
        foregroundNotificationConfig: const ForegroundNotificationConfig(
          notificationTitle: 'ODİN — Follow Me aktif',
          notificationText: 'Konum İHA\'ya gönderiliyor',
          notificationChannelName: 'ODİN Konum Servisi',
          enableWakeLock: true,
          enableWifiLock: true,
          setOngoing: true,
        ),
      );
    }
    return const LocationSettings(
      accuracy: LocationAccuracy.high,
      distanceFilter: 1,
    );
  }

  /// GPS stream başlatır. [onPosition] her yeni konumda çağrılır.
  Future<void> startListening({
    required void Function(Position p) onPosition,
    required void Function(String error) onError,
  }) async {
    final enabled = await Geolocator.isLocationServiceEnabled();
    if (!enabled) {
      onError('Lütfen GPS\'inizi açın');
      return;
    }
    await _sub?.cancel();
    _sub = Geolocator.getPositionStream(locationSettings: _buildSettings()).listen(
      onPosition,
      onError: (e) => onError(e.toString()),
    );
    debugPrint('📍 GPS dinleniyor');
  }

  void stop() {
    _sub?.cancel();
    _sub = null;
  }
}
