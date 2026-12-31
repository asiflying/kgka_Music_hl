import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../models/music_models.dart';

enum AudioOutputTarget {
  phone,
  xiaoya,
}

enum XiaoyaControlResult {
  ok,
  notOwned,
  unreachable,
}

class XiaoyaStatus {
  const XiaoyaStatus({
    required this.state,
    required this.pos,
    required this.duration,
    required this.volume,
    required this.trackSeq,
    required this.endedSeq,
    this.error = '',
    this.title = '',
  });

  final String state; // stopped, loading, playing, paused, error
  final double pos;
  final double duration;
  final int volume;
  final int trackSeq;
  final int endedSeq;
  final String error;
  final String title;

  bool get isPlaying => state == 'playing';
  bool get isLoading => state == 'loading';
  bool get isPaused => state == 'paused';
  bool get isError => state == 'error';

  factory XiaoyaStatus.fromJson(Map<String, dynamic> json) {
    final track = json['track'] as Map<String, dynamic>?;
    return XiaoyaStatus(
      state: (json['state'] ?? 'stopped').toString(),
      pos: (json['pos'] as num?)?.toDouble() ?? 0.0,
      duration: (json['duration'] as num?)?.toDouble() ?? 0.0,
      volume: (json['volume'] as num?)?.toInt() ?? 50,
      trackSeq: (json['trackSeq'] as num?)?.toInt() ?? 0,
      endedSeq: (json['endedSeq'] as num?)?.toInt() ?? 0,
      error: (json['error'] ?? '').toString(),
      title: (track?['title'] ?? '').toString(),
    );
  }
}

/// Manages remote audio output to a Xiaoya Home speaker running `xiaoya-web`.
class XiaoyaOutputService extends ChangeNotifier {
  static const _prefTargetKey = 'xiaoya.output_target';
  static const _prefBaseUrlKey = 'xiaoya.base_url';
  static const defaultBaseUrl = 'http://192.168.1.100:8080';

  AudioOutputTarget _target = AudioOutputTarget.phone;
  String _baseUrl = defaultBaseUrl;
  bool _connected = false;
  int _volume = 50;
  String? _lastError;
  XiaoyaStatus? _lastStatus;
  Timer? _pollTimer;
  bool _pollInFlight = false;
  int _activeTrackSeq = -1;
  int _lastEndedSeq = -1;
  int _ownershipEpoch = 0;
  bool _ownsActiveTrack = false;
  bool _takenOverByOther = false;

  void Function(XiaoyaStatus status)? onStatus;
  void Function()? onTrackEnded;
  void Function(XiaoyaStatus status)? onTakenOver;

  AudioOutputTarget get target => _target;
  bool get isXiaoya => _target == AudioOutputTarget.xiaoya;
  String get baseUrl => _baseUrl;
  bool get connected => _connected;
  int get volume => _volume;
  String? get lastError => _lastError;
  XiaoyaStatus? get lastStatus => _lastStatus;
  bool get ownsActiveTrack => _ownsActiveTrack;
  bool get takenOverByOther => _takenOverByOther;

  static String normalizeBaseUrl(String raw) {
    var s = raw.trim();
    if (s.isEmpty) return defaultBaseUrl;
    if (!s.startsWith('http://') && !s.startsWith('https://')) {
      s = 'http://$s';
    }
    while (s.endsWith('/')) {
      s = s.substring(0, s.length - 1);
    }
    if (!RegExp(r':\d+$').hasMatch(s)) {
      s = '$s:8080';
    }
    return s;
  }

  Future<void> restore() async {
    final prefs = await SharedPreferences.getInstance();
    final savedUrl = prefs.getString(_prefBaseUrlKey);
    if (savedUrl != null && savedUrl.trim().isNotEmpty) {
      _baseUrl = normalizeBaseUrl(savedUrl);
    }
    final savedTarget = prefs.getString(_prefTargetKey);
    if (savedTarget == 'xiaoya') {
      _target = AudioOutputTarget.xiaoya;
      _startPolling();
      unawaited(testConnection());
    }
    notifyListeners();
  }

  Future<void> setBaseUrl(String raw) async {
    final next = normalizeBaseUrl(raw);
    _baseUrl = next;
    _lastError = null;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefBaseUrlKey, next);
    notifyListeners();
  }

  Future<void> setTarget(AudioOutputTarget target) async {
    if (_target == target) return;
    _target = target;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefTargetKey, target.name);
    if (target == AudioOutputTarget.xiaoya) {
      _startPolling();
      unawaited(testConnection());
    } else {
      _stopPolling();
    }
    notifyListeners();
  }

  void _startPolling() {
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(const Duration(milliseconds: 900), (_) {
      if (_target == AudioOutputTarget.xiaoya) {
        unawaited(_pollOnce());
      }
    });
  }

  void _stopPolling() {
    _pollTimer?.cancel();
    _pollTimer = null;
  }

  Uri _uri(String path) => Uri.parse('$_baseUrl$path');

  Future<XiaoyaStatus?> _fetchStatus({Duration timeout = const Duration(seconds: 3)}) async {
    final resp = await http.get(_uri('/api/status')).timeout(timeout);
    if (resp.statusCode != 200) {
      throw Exception('HTTP ${resp.statusCode}');
    }
    final map = jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
    if (map['ok'] != true) {
      throw Exception((map['error'] ?? '小雅返回错误').toString());
    }
    final statusMap = map['status'] as Map<String, dynamic>? ?? {};
    return XiaoyaStatus.fromJson(statusMap);
  }

  Future<bool> testConnection() async {
    try {
      final st = await _fetchStatus(timeout: const Duration(seconds: 4));
      if (st == null) return false;
      _connected = true;
      _volume = st.volume;
      _lastStatus = st;
      _lastError = null;
      if (_lastEndedSeq < 0) _lastEndedSeq = st.endedSeq;
      notifyListeners();
      return true;
    } catch (e) {
      _connected = false;
      _lastError = '连接失败：$e';
      notifyListeners();
      return false;
    }
  }

  Future<void> _pollOnce() async {
    if (_pollInFlight) return;
    _pollInFlight = true;
    final epoch = _ownershipEpoch;
    try {
      final st = await _fetchStatus();
      if (st == null) return;
      final wasConnected = _connected;
      _connected = true;
      _volume = st.volume;
      _lastStatus = st;
      _lastError = null;

      // Ignore ownership transitions if playUrl()/stop() updated ownership
      // while this poll request was already in flight.
      if (epoch != _ownershipEpoch) {
        if (!wasConnected) notifyListeners();
        return;
      }

      if (_lastEndedSeq < 0) {
        _lastEndedSeq = st.endedSeq;
      }

      // Only sync playback status/position/ended when THIS phone owns the
      // currently playing trackSeq on the speaker. If PC EchoMusic or Web UI
      // started another song, mark takenOver and stop overriding phone UI state.
      if (_ownsActiveTrack && _activeTrackSeq > 0) {
        if (st.trackSeq != _activeTrackSeq) {
          _ownsActiveTrack = false;
          _takenOverByOther = true;
          _lastEndedSeq = st.endedSeq;
          onTakenOver?.call(st);
          notifyListeners();
          return;
        }
        onStatus?.call(st);
        if (st.endedSeq > _lastEndedSeq) {
          _lastEndedSeq = st.endedSeq;
          onTrackEnded?.call();
        }
      } else {
        // Not currently owning the speaker track: track endedSeq silently
        // without driving phone UI or triggering phone queue auto-next.
        _lastEndedSeq = st.endedSeq;
      }
      if (!wasConnected) notifyListeners();
    } catch (e) {
      if (_connected) {
        _connected = false;
        _lastError = '连接断开';
        notifyListeners();
      }
    } finally {
      _pollInFlight = false;
    }
  }

  /// Fetches live `/api/status` right before sending resume/pause/seek so we
  /// never act on another client's song (e.g. PC EchoMusic took over inside
  /// the 900ms poll window or while the app was backgrounded).
  Future<XiaoyaControlResult> _verifyOwnershipLive({
    bool markTakenOver = true,
  }) async {
    if (!_ownsActiveTrack || _activeTrackSeq <= 0) {
      return XiaoyaControlResult.notOwned;
    }
    final epoch = _ownershipEpoch;
    try {
      final st = await _fetchStatus(timeout: const Duration(milliseconds: 2500));
      if (st == null) return XiaoyaControlResult.unreachable;
      _connected = true;
      _volume = st.volume;
      _lastStatus = st;
      _lastError = null;
      if (epoch != _ownershipEpoch) {
        return _ownsActiveTrack
            ? XiaoyaControlResult.ok
            : XiaoyaControlResult.notOwned;
      }
      if (st.trackSeq != _activeTrackSeq) {
        _ownsActiveTrack = false;
        _takenOverByOther = true;
        _lastEndedSeq = st.endedSeq;
        if (markTakenOver) onTakenOver?.call(st);
        notifyListeners();
        return XiaoyaControlResult.notOwned;
      }
      if (st.state == 'stopped' || st.state == 'error') {
        _ownsActiveTrack = false;
        notifyListeners();
        return XiaoyaControlResult.notOwned;
      }
      return XiaoyaControlResult.ok;
    } catch (e) {
      _connected = false;
      _lastError = '连接失败：$e';
      notifyListeners();
      return XiaoyaControlResult.unreachable;
    }
  }

  Future<XiaoyaStatus> _postControl(Map<String, dynamic> body) async {
    final resp = await http
        .post(
          _uri('/api/control'),
          headers: const {'Content-Type': 'application/json'},
          body: jsonEncode(body),
        )
        .timeout(const Duration(seconds: 5));
    if (resp.statusCode != 200) {
      throw Exception('HTTP ${resp.statusCode}');
    }
    final map = jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
    if (map['ok'] != true) {
      throw Exception((map['error'] ?? '控制失败').toString());
    }
    final st = XiaoyaStatus.fromJson(map['status'] as Map<String, dynamic>? ?? {});
    _connected = true;
    _volume = st.volume;
    _lastStatus = st;
    _lastError = null;
    notifyListeners();
    return st;
  }

  Future<XiaoyaStatus> playUrl({
    required Song song,
    required String url,
    Duration initialPosition = Duration.zero,
  }) async {
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      throw StateError('小雅音箱暂不支持播放手机本地文件，请切回「手机扬声器」或播在线歌曲');
    }
    final resp = await http
        .post(
          _uri('/api/play'),
          headers: const {'Content-Type': 'application/json'},
          body: jsonEncode({
            'track': {
              'id': 'kugou:${song.hash.isNotEmpty ? song.hash : song.id}',
              'title': song.title,
              'artist': song.artist,
              'album': song.albumName ?? '',
              'albumId': song.albumId ?? '',
              'trackId': song.albumAudioId ?? '',
              'cover': song.coverUrl ?? '',
              'duration': song.duration?.inSeconds ?? 0,
              'source': 'url',
              'url': url,
            },
          }),
        )
        .timeout(const Duration(seconds: 10));
    if (resp.statusCode != 200) {
      throw Exception('小雅音箱响应错误 (HTTP ${resp.statusCode})');
    }
    final map = jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
    if (map['ok'] != true) {
      throw Exception((map['error'] ?? '小雅播放失败').toString());
    }
    final st = XiaoyaStatus.fromJson(map['status'] as Map<String, dynamic>? ?? {});
    _ownershipEpoch++;
    final pushedSeq = st.trackSeq;
    _connected = true;
    _volume = st.volume;
    _lastStatus = st;
    _activeTrackSeq = pushedSeq;
    _lastEndedSeq = st.endedSeq;
    _ownsActiveTrack = true;
    _takenOverByOther = false;
    _lastError = null;
    notifyListeners();

    if (initialPosition.inSeconds >= 2) {
      unawaited(Future<void>.delayed(const Duration(milliseconds: 900), () async {
        if (!_ownsActiveTrack || _activeTrackSeq != pushedSeq) return;
        try {
          await seek(initialPosition);
        } catch (_) {}
      }));
    }
    return st;
  }

  Future<XiaoyaControlResult> pause() async {
    final ownership = await _verifyOwnershipLive();
    if (ownership != XiaoyaControlResult.ok) return ownership;
    try {
      await _postControl({'action': 'pause'});
      return XiaoyaControlResult.ok;
    } catch (e) {
      _lastError = '$e';
      notifyListeners();
      return XiaoyaControlResult.unreachable;
    }
  }

  Future<XiaoyaControlResult> resume() async {
    final ownership = await _verifyOwnershipLive();
    if (ownership != XiaoyaControlResult.ok) return ownership;
    try {
      await _postControl({'action': 'resume'});
      return XiaoyaControlResult.ok;
    } catch (e) {
      _lastError = '$e';
      notifyListeners();
      return XiaoyaControlResult.unreachable;
    }
  }

  Future<void> stop() async {
    final owned = _ownsActiveTrack;
    _ownershipEpoch++;
    _ownsActiveTrack = false;
    _takenOverByOther = false;
    if (!owned) {
      notifyListeners();
      return;
    }
    try {
      await _postControl({'action': 'stop'});
    } catch (_) {}
  }

  Future<XiaoyaControlResult> seek(Duration position) async {
    final ownership = await _verifyOwnershipLive();
    if (ownership != XiaoyaControlResult.ok) return ownership;
    try {
      await _postControl({
        'action': 'seek',
        'value': position.inMilliseconds / 1000.0,
      });
      return XiaoyaControlResult.ok;
    } catch (_) {
      return XiaoyaControlResult.unreachable;
    }
  }

  Future<void> setVolume(int pct) async {
    final clamped = pct.clamp(0, 100);
    _volume = clamped;
    notifyListeners();
    try {
      await _postControl({'action': 'volume', 'value': clamped});
    } catch (e) {
      _lastError = '$e';
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _stopPolling();
    super.dispose();
  }
}
