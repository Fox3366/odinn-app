import 'dart:math' as math;

/// İki koordinat arasındaki büyük daire mesafesini metre cinsinden döndürür.
///
/// FollowService ve TelemetryService'te ayrı ayrı kopyalanmıştı; tek yerden
/// yönetilsin diye buraya taşındı.
double haversineMeters(double lat1, double lon1, double lat2, double lon2) {
  const r = 6371000.0;
  final dLat = (lat2 - lat1) * math.pi / 180;
  final dLon = (lon2 - lon1) * math.pi / 180;
  final a = math.sin(dLat / 2) * math.sin(dLat / 2) +
      math.cos(lat1 * math.pi / 180) *
          math.cos(lat2 * math.pi / 180) *
          math.sin(dLon / 2) *
          math.sin(dLon / 2);
  return r * 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
}
