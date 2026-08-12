import 'dart:io';
import 'dart:async';
import 'package:flutter/foundation.dart';

/// Yalnızca UDP soket yaşam döngüsünü yönetir.
/// Veri parse işlemi bu sınıfın dışındadır.
class UdpSocketService {
  RawDatagramSocket? _socket;
  final int port;

  /// Soket açılamadıysa sebebi burada tutulur (UI'a gösterilmek üzere).
  String? lastError;

  bool get isOpen => _socket != null;

  UdpSocketService({required this.port});

  /// Soketi açar ve gelen datagramları [onData] callback'ine iletir.
  ///
  /// Başarılı olursa `true` döner. Başarısızlıkta hata yutulmaz; sebep
  /// [lastError] üzerinden okunabilir. Android'de en sık görülen sebep
  /// manifest'te INTERNET izninin bulunmamasıdır.
  Future<bool> bind(void Function(Datagram) onData) async {
    try {
      _socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, port);
      _socket!.listen((event) {
        if (event == RawSocketEvent.read) {
          final dg = _socket?.receive();
          if (dg != null) onData(dg);
        }
      });
      lastError = null;
      debugPrint('UDP soket acildi (port $port)');
      return true;
    } catch (e) {
      lastError = 'UDP $port portu acilamadi: $e';
      debugPrint(lastError);
      return false;
    }
  }

  /// Veri gönderir. Soket kapalıysa sessizce geçer.
  bool send(List<int> data, String host, int destPort) {
    final socket = _socket;
    if (socket == null) return false;
    try {
      socket.send(data, InternetAddress(host), destPort);
      return true;
    } catch (e) {
      lastError = 'UDP gonderim hatasi: $e';
      debugPrint(lastError);
      return false;
    }
  }

  void close() {
    _socket?.close();
    _socket = null;
  }
}
