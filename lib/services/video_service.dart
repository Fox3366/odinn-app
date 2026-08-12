import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';

/// PC'deki `odin_video_sender.py` betiğinden gelen parçalanmış (chunked) JPEG
/// karelerini toplar ve tam kare olarak yayınlar.
///
/// Protokol: her datagram 8 baytlık başlıkla başlar —
/// `frameId (uint32 BE) | chunkIndex (uint16 BE) | totalChunks (uint16 BE)`.
class VideoService {
  static const int _port = 5600;

  /// Bu süre boyunca hiç veri gelmezse bağlantı koptu sayılır.
  static const Duration _connTimeout = Duration(seconds: 3);

  /// Bir karenin tüm parçalarının gelmesi için tanınan süre.
  static const Duration _frameAssemblyTimeout = Duration(milliseconds: 150);

  final _frameCtrl = StreamController<Uint8List>.broadcast();
  final _connCtrl = StreamController<bool>.broadcast();

  Stream<Uint8List> get frameStream => _frameCtrl.stream;
  Stream<bool> get connectionStream => _connCtrl.stream;

  RawDatagramSocket? _socket;
  Timer? _timeoutTimer;
  Timer? _pingTimer;
  Timer? _chunkTimeoutTimer;
  String? _targetIp;

  /// Soket açılamadıysa sebebi.
  String? lastError;

  /// En son yayınlanan bağlantı durumu — her datagramda tekrar yayın yapmamak için.
  bool _connected = false;

  // Frame montajı için
  int _currentFrameId = -1;
  final Map<int, Uint8List> _chunks = {};
  int _expectedChunks = 0;

  void setTarget(String ip) {
    _targetIp = ip;
  }

  Future<bool> start() async {
    try {
      _socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, _port);
      _socket!.listen((event) {
        if (event == RawSocketEvent.read) {
          final dg = _socket?.receive();
          if (dg != null) _processDatagram(dg.data);
        }
      });

      // Otonom (Zero-Config) Keşif için Ping
      _pingTimer = Timer.periodic(const Duration(seconds: 2), (_) {
        final ip = _targetIp;
        final socket = _socket;
        if (ip != null && ip.isNotEmpty && socket != null) {
          try {
            socket.send([1], InternetAddress(ip), _port);
          } catch (_) {}
        }
      });

      lastError = null;
      debugPrint('Video servisi baslatildi (Port: $_port)');
      return true;
    } catch (e) {
      lastError = 'Video soketi ($_port) acilamadi: $e';
      debugPrint(lastError);
      return false;
    }
  }

  void _processDatagram(Uint8List data) {
    if (data.length < 8) return;

    final bd = ByteData.view(data.buffer, data.offsetInBytes, data.length);
    final frameId = bd.getUint32(0, Endian.big);
    final chunkIdx = bd.getUint16(4, Endian.big);
    final totalChunks = bd.getUint16(6, Endian.big);

    if (totalChunks == 0 || chunkIdx >= totalChunks) return;

    _updateConnection();

    if (frameId != _currentFrameId) {
      // UDP sirali gelmeyebilir: yeni kare basladiktan sonra damlayan eski
      // parcalar mevcut kareyi silip montaji bastan baslatmasin.
      if (_currentFrameId >= 0 && _isOlderFrame(frameId)) return;

      _currentFrameId = frameId;
      _chunks.clear();
      _expectedChunks = totalChunks;

      // Zaman asimi kare basina bir kez kurulur; her datagramda timer
      // yaratip iptal etmek gereksiz yuk olusturuyordu.
      _chunkTimeoutTimer?.cancel();
      _chunkTimeoutTimer = Timer(_frameAssemblyTimeout, () {
        if (_chunks.isNotEmpty) {
          debugPrint('Frame $_currentFrameId eksik parca nedeniyle dusuruldu '
              '(${_chunks.length}/$_expectedChunks).');
          _chunks.clear();
        }
      });
    }

    _chunks[chunkIdx] = data.sublist(8);

    // Tüm parçalar geldiyse resmi birleştir
    if (_chunks.length == _expectedChunks && _expectedChunks > 0) {
      _chunkTimeoutTimer?.cancel();
      _assembleFrame();
    }
  }

  /// [frameId] mevcut kareden geride mi? uint32 sarmasini da hesaba katar.
  bool _isOlderFrame(int frameId) {
    final forwardDistance = (frameId - _currentFrameId) & 0xFFFFFFFF;
    return forwardDistance > 0x80000000;
  }

  void _assembleFrame() {
    int totalLen = 0;
    for (int i = 0; i < _expectedChunks; i++) {
      final c = _chunks[i];
      if (c == null) return; // Eksik parça varsa iptal
      totalLen += c.length;
    }

    final frameData = Uint8List(totalLen);
    int offset = 0;
    for (int i = 0; i < _expectedChunks; i++) {
      final c = _chunks[i]!;
      frameData.setAll(offset, c);
      offset += c.length;
    }

    if (!_frameCtrl.isClosed) _frameCtrl.add(frameData);
    _chunks.clear();
  }

  void _updateConnection() {
    // Durum degismediyse yayin yapma: aksi halde her chunk icin (saniyede
    // yuzlerce kez) UI state'i yeniden emit ediliyordu.
    if (!_connected) {
      _connected = true;
      if (!_connCtrl.isClosed) _connCtrl.add(true);
    }
    _timeoutTimer?.cancel();
    _timeoutTimer = Timer(_connTimeout, () {
      _connected = false;
      if (!_connCtrl.isClosed) _connCtrl.add(false);
    });
  }

  void dispose() {
    _pingTimer?.cancel();
    _timeoutTimer?.cancel();
    _chunkTimeoutTimer?.cancel();
    _socket?.close();
    _socket = null;
    _frameCtrl.close();
    _connCtrl.close();
  }
}
