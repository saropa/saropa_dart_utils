/// File based lease (lock) with heartbeat and stale recovery.
///
/// No flock: acquisition is an exclusive file create (O_EXCL / CREATE_NEW, atomic
/// on every supported OS). A lease is stale when its pid is dead, the pid was
/// reused (Linux start-time token), or the heartbeat file is older than
/// [FileLease.staleAfter]. Stale recovery is serialised by a short-lived guard
/// file so two recoverers cannot steal a lease a third one just created.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'platform.dart';
import '../json_access.dart'; // jsonReq/jsonOpt: lint-clean JSON reads

/// Who holds a lease.
class LeaseInfo {
  LeaseInfo({
    required this.pid,
    required this.startedAt,
    required this.command,
    required this.token,
    this.procStart,
    this.fingerprint,
    this.root,
  });

  factory LeaseInfo.mine(
    String command, {
    String? fingerprint,
    String? root,
  }) =>
      LeaseInfo(
        pid: selfPid,
        startedAt: DateTime.now().toUtc(),
        command: command,
        token:
            '$selfPid-${DateTime.now().microsecondsSinceEpoch}-${Random().nextInt(1 << 30)}',
        procStart: procStartToken(selfPid),
        fingerprint: fingerprint,
        root: root,
      );

  factory LeaseInfo.fromJson(Map<String, dynamic> j) => LeaseInfo(
        pid: jsonReq<int>(j, 'pid'),
        startedAt: _parseStartedAt(jsonReq<String>(j, 'startedAt')),
        command: (jsonOpt<String>(j, 'command')) ?? '',
        token: (jsonOpt<String>(j, 'token')) ?? '',
        procStart: jsonOpt<String>(j, 'procStart'),
        fingerprint: jsonOpt<String>(j, 'fingerprint'),
        root: jsonOpt<String>(j, 'root'),
      );

  /// tryParse + explicit FormatException: a corrupt lease file must fail
  /// loudly with the same exception type DateTime.parse threw, plus a message.
  static DateTime _parseStartedAt(String raw) =>
      DateTime.tryParse(raw) ??
      (throw FormatException('invalid lease startedAt', raw));

  final int pid;
  final DateTime startedAt;
  final String command;
  final String token;
  final String? procStart;
  final String? fingerprint;
  final String? root;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'pid': pid,
        'startedAt': startedAt.toIso8601String(),
        'command': command,
        'token': token,
        if (procStart != null) 'procStart': procStart,
        if (fingerprint != null) 'fingerprint': fingerprint,
        if (root != null) 'root': root,
      };
}

/// Snapshot of an existing lease.
class LeaseHolder {
  LeaseHolder(this.info, this.heartbeatAge, this.progress, this.staleReason);

  /// Null while the file is being created or is unreadable.
  final LeaseInfo? info;
  final Duration heartbeatAge;

  /// Last progress snapshot written by the holder's heartbeat, if any.
  final Map<String, dynamic>? progress;

  /// Non-null when the lease is stale (dead pid, reused pid, old heartbeat, unreadable).
  final String? staleReason;

  bool get stale => staleReason != null;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'pid': info?.pid,
        'startedAt': info?.startedAt.toIso8601String(),
        'command': info?.command,
        'heartbeatAgeMs': heartbeatAge.inMilliseconds,
        'stale': stale,
        if (staleReason != null) 'staleReason': staleReason,
        if (progress != null) 'progress': progress,
      };
}

/// Outcome of one acquisition attempt.
class LeaseAttempt {
  LeaseAttempt.acquired({this.recovered}) : holder = null;
  LeaseAttempt.held(this.holder) : recovered = null;

  /// Non-null when we got the lease by recovering a stale one (the reason).
  final String? recovered;

  /// The live holder when acquisition failed.
  final LeaseHolder? holder;
  bool get ok => holder == null;
}

typedef PidProbe = bool Function(int pid);

class FileLease {
  FileLease(
    this.path, {
    this.staleAfter = const Duration(seconds: 30),
    this.heartbeatEvery = const Duration(seconds: 3),
    PidProbe? probe,
    bool useIsolate = true,
  })  : _probe = probe ?? pidAlive,
        _useIsolate = useIsolate;

  final String path;
  final Duration staleAfter;
  final Duration heartbeatEvery;
  final PidProbe _probe;
  final bool _useIsolate;

  String get hbPath => '$path.hb';
  String get guardPath => '$path.guard';

  LeaseInfo? _mine;
  Isolate? _hbIsolate;
  SendPort? _hbPort;
  Timer? _hbTimer;
  String? _pendingProgress;

  bool get held => _mine != null;
  LeaseInfo? get info => _mine;

  /// Reads the current lease, or null when none exists.
  LeaseHolder? read() {
    final f = File(path);
    FileStat st;
    try {
      st = f.statSync();
      if (st.type == FileSystemEntityType.notFound) return null;
    } on Object {
      return null;
    }
    final now = DateTime.now();
    LeaseInfo? info;
    try {
      info = LeaseInfo.fromJson(
        jsonDecode(f.readAsStringSync()) as Map<String, dynamic>,
      );
    } on Object {
      info = null;
    }
    var hbTime = st.modified;
    Map<String, dynamic>? progress;
    try {
      final hb = File(hbPath);
      final hs = hb.statSync();
      if (hs.type != FileSystemEntityType.notFound) {
        hbTime = hs.modified;
        try {
          progress = jsonDecode(hb.readAsStringSync()) as Map<String, dynamic>;
        } on Object {
          progress = null; // partial write: ignore
        }
      }
    } on Object {
      // no heartbeat file yet
    }
    final age = now.difference(hbTime);
    String? reason;
    if (info == null) {
      if (age > const Duration(seconds: 5)) reason = 'unreadable lock file';
    } else if (!_probe(info.pid)) {
      reason = 'pid ${info.pid} is not running';
    } else if (info.procStart != null &&
        procStartToken(info.pid) != null &&
        procStartToken(info.pid) != info.procStart) {
      reason = 'pid ${info.pid} was reused by another process';
    } else if (age > staleAfter) {
      reason = 'no heartbeat for ${age.inSeconds}s';
    }
    return LeaseHolder(
      info,
      age < Duration.zero ? Duration.zero : age,
      progress,
      reason,
    );
  }

  /// One non-blocking attempt. Throws [FileSystemException] only when the lease
  /// directory is unusable (read-only, permissions): callers degrade gracefully.
  LeaseAttempt tryAcquire(LeaseInfo mine) {
    Directory(File(path).parent.path).createSync(recursive: true);
    for (var attempt = 0; attempt < 3; attempt++) {
      if (_create(mine)) return LeaseAttempt.acquired();
      final h = read();
      if (h == null) continue; // vanished between create and read: retry
      if (!h.stale) return LeaseAttempt.held(h);
      final guard = File(guardPath);
      if (!_createGuard(guard))
        return LeaseAttempt.held(h); // someone else is recovering
      try {
        final again = read();
        if (again != null &&
            again.stale &&
            again.info?.token == h.info?.token) {
          _deleteQuiet(path);
          _deleteQuiet(hbPath);
        }
        if (_create(mine))
          return LeaseAttempt.acquired(recovered: h.staleReason);
      } finally {
        _deleteQuiet(guardPath);
      }
    }
    final h = read();
    return h == null
        ? LeaseAttempt.held(LeaseHolder(null, Duration.zero, null, null))
        : LeaseAttempt.held(h);
  }

  bool _create(LeaseInfo mine) {
    try {
      File(path).createSync(exclusive: true);
    } on FileSystemException {
      if (File(path).existsSync()) return false;
      rethrow;
    }
    File(path).writeAsStringSync(jsonEncode(mine.toJson()));
    try {
      File(hbPath).writeAsStringSync(
        jsonEncode(<String, dynamic>{
          'ts': DateTime.now().toUtc().toIso8601String(),
        }),
      );
    } on Object {
      // heartbeat falls back to the lock file mtime
    }
    _mine = mine;
    return true;
  }

  bool _createGuard(File g) {
    try {
      g.createSync(exclusive: true);
      return true;
    } on FileSystemException {
      try {
        if (DateTime.now().difference(g.statSync().modified) >
            const Duration(seconds: 10)) {
          g.deleteSync(); // crashed recoverer; next attempt gets it
        }
      } on Object {
        // ignore
      }
      return false;
    }
  }

  static void _deleteQuiet(String p) {
    try {
      File(p).deleteSync();
    } on Object {
      // already gone / not ours
    }
  }

  /// Starts the heartbeat (a tiny isolate, so a busy main isolate cannot look dead).
  Future<void> startHeartbeat() async {
    if (_mine == null || _hbIsolate != null || _hbTimer != null) return;
    if (_useIsolate) {
      try {
        final rp = ReceivePort();
        _hbIsolate = await Isolate.spawn(_heartbeatMain, <Object>[
          rp.sendPort,
          hbPath,
          heartbeatEvery.inMilliseconds,
          path,
          _mine!.token,
        ]);
        final first = await rp.first.timeout(const Duration(seconds: 2));
        _hbPort = first as SendPort;
        final pending = _pendingProgress;
        if (pending != null) _hbPort!.send(pending);
        return;
      } on Object {
        _hbIsolate?.kill(priority: Isolate.immediate);
        _hbIsolate = null;
      }
    }
    _hbTimer = Timer.periodic(
      heartbeatEvery,
      (_) => _writeHb(_pendingProgress),
    );
  }

  /// Publishes a small progress snapshot with the next heartbeat.
  void setProgress(Map<String, dynamic> snapshot) {
    final s = jsonEncode(<String, dynamic>{
      ...snapshot,
      'ts': DateTime.now().toUtc().toIso8601String(),
    });
    _pendingProgress = s;
    _hbPort?.send(s);
  }

  void _writeHb(String? content) {
    final mine = _mine;
    // A holder whose lease was recovered by someone else (e.g. after sleep) must not keep
    // refreshing the new holder's heartbeat file.
    if (mine != null && !_lockTokenMatches(path, mine.token)) {
      _hbTimer?.cancel();
      _hbTimer = null;
      return;
    }
    try {
      File(hbPath).writeAsStringSync(
        content ??
            jsonEncode(<String, dynamic>{
              'ts': DateTime.now().toUtc().toIso8601String(),
            }),
      );
    } on Object {
      // best effort
    }
  }

  /// Stops the heartbeat and removes the lease if it is still ours.
  void release() {
    _hbTimer?.cancel();
    _hbTimer = null;
    _hbPort?.send('stop');
    _hbIsolate?.kill(priority: Isolate.immediate);
    _hbIsolate = null;
    _hbPort = null;
    final mine = _mine;
    _mine = null;
    if (mine == null) return;
    final cur = read();
    if (cur?.info?.token == mine.token) {
      _deleteQuiet(path);
      _deleteQuiet(hbPath);
    }
  }
}

void _heartbeatMain(List<Object> args) {
  final reply = args[0] as SendPort;
  final hb = args[1] as String;
  final every = Duration(milliseconds: args[2] as int);
  final lockPath = args[3] as String;
  final token = args[4] as String;
  final rp = ReceivePort();
  var content = jsonEncode(<String, dynamic>{
    'ts': DateTime.now().toUtc().toIso8601String(),
  });
  late final Timer t;
  void write() {
    // Stop refreshing once the lease no longer carries our token (recovered by another holder).
    if (!_lockTokenMatches(lockPath, token)) {
      t.cancel();
      return;
    }
    try {
      File(hb).writeAsStringSync(content);
    } on Object {
      // best effort
    }
  }

  t = Timer.periodic(every, (_) => write());
  rp.listen((Object? m) {
    if (m == 'stop') {
      t.cancel();
      rp.close();
    } else if (m is String) {
      content = m;
    }
  });
  reply.send(rp.sendPort);
}

/// True when the lock file at [lockPath] still carries [token] (cheap, no staleness logic).
bool _lockTokenMatches(String lockPath, String token) {
  try {
    final j = jsonDecode(File(lockPath).readAsStringSync());
    return j is Map && j['token'] == token;
  } on Object {
    return false;
  }
}
