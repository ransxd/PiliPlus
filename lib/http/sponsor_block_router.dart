import 'dart:math' as math;

enum ServerNodeKind {
  primary('主站'),
  alias('官方别名'),
  mirror('官方镜像'),
  custom('自定义'),
  ;

  final String label;
  const ServerNodeKind(this.label);
}

enum ServerNodeHealthState {
  available('正常'),
  recovering('恢复中'),
  open('熔断中'),
  ;

  final String label;
  const ServerNodeHealthState(this.label);
}

class OfficialServerNode {
  final String id;
  final String address;
  final ServerNodeKind kind;

  const OfficialServerNode({
    required this.id,
    required this.address,
    required this.kind,
  });
}

class ServerNodeStatus {
  final String address;
  final ServerNodeKind kind;
  final bool active;
  final ServerNodeHealthState healthState;
  final DateTime? openUntil;
  final int backoffLevel;

  const ServerNodeStatus({
    required this.address,
    required this.kind,
    required this.active,
    required this.healthState,
    this.openUntil,
    this.backoffLevel = 0,
  });
}

class _NodeHealth {
  DateTime? openUntil;
  int backoffLevel = 0;

  bool isOpen(DateTime now) => openUntil != null && openUntil!.isAfter(now);
}

/// Manages official/custom SponsorBlock server nodes, failover ordering,
/// and circuit-breaker backoff modeled after BilibiliSponsorBlock's ServerRouter.
class SponsorBlockServerRouter {
  SponsorBlockServerRouter({
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  static const List<OfficialServerNode> officialNodes = [
    OfficialServerNode(
      id: 'official-primary',
      address: 'https://bsbsb.top',
      kind: ServerNodeKind.primary,
    ),
    OfficialServerNode(
      id: 'official-alias',
      address: 'https://bsbsb.cc',
      kind: ServerNodeKind.alias,
    ),
    OfficialServerNode(
      id: 'official-mirror',
      address: 'http://103.236.70.57:9876',
      kind: ServerNodeKind.mirror,
    ),
  ];

  static const List<Duration> _backoffDurations = [
    Duration(minutes: 5),
    Duration(minutes: 15),
    Duration(hours: 1),
    Duration(hours: 6),
  ];

  final DateTime Function() _now;
  final Map<String, _NodeHealth> _health = {};
  String? _activeAddress;

  static String normalizeAddress(String address) {
    return address.trim().replaceAll(RegExp(r'/+$'), '');
  }

  static bool isValidServerAddress(String address) {
    final normalized = normalizeAddress(address);
    if (normalized.isEmpty) return false;
    final uri = Uri.tryParse(normalized);
    return uri != null &&
        (uri.scheme == 'http' || uri.scheme == 'https') &&
        uri.host.isNotEmpty;
  }

  static bool _isEquivalentPrimary(String a, String b) {
    const primarySet = {'https://bsbsb.top', 'https://www.bsbsb.top'};
    return primarySet.contains(a) && primarySet.contains(b);
  }

  static List<String> buildServerList({
    required String primary,
    required bool followOfficialMirrors,
    required List<String> customMirrors,
  }) {
    final list = <String>[];
    void addUnique(String raw) {
      final norm = normalizeAddress(raw);
      if (norm.isEmpty) return;
      if (!list.any(
        (existing) => existing == norm || _isEquivalentPrimary(existing, norm),
      )) {
        list.add(norm);
      }
    }

    addUnique(primary);
    if (followOfficialMirrors) {
      for (final node in officialNodes) {
        addUnique(node.address);
      }
    }
    for (final custom in customMirrors) {
      addUnique(custom);
    }
    return list;
  }

  static ServerNodeKind getNodeKind(String address, {String? primary}) {
    final norm = normalizeAddress(address);
    if (norm == 'https://www.bsbsb.top') {
      return ServerNodeKind.primary;
    }
    for (final node in officialNodes) {
      if (node.address == norm) return node.kind;
    }
    if (primary != null && normalizeAddress(primary) == norm) {
      return ServerNodeKind.primary;
    }
    return ServerNodeKind.custom;
  }

  List<String> selectCandidates(List<String> addresses) {
    if (addresses.isEmpty) return const [];
    final now = _now();
    final healthy = <String>[];
    final open = <String>[];

    for (final addr in addresses) {
      final health = _health[addr];
      if (health != null && health.isOpen(now)) {
        open.add(addr);
      } else {
        healthy.add(addr);
      }
    }

    if (_activeAddress != null && healthy.contains(_activeAddress)) {
      healthy
        ..remove(_activeAddress)
        ..insert(0, _activeAddress!);
    }

    if (healthy.isNotEmpty) {
      return healthy;
    }

    // All nodes are open: try the one closest to expiry so recovery can happen.
    open.sort((a, b) {
      final aUntil = _health[a]?.openUntil ?? now;
      final bUntil = _health[b]?.openUntil ?? now;
      return aUntil.compareTo(bUntil);
    });
    return open.take(1).toList();
  }

  void recordSuccess(String address) {
    final norm = normalizeAddress(address);
    _health.putIfAbsent(norm, _NodeHealth.new)
      ..backoffLevel = 0
      ..openUntil = null;
    _activeAddress = norm;
  }

  void recordFailure(String address) {
    final norm = normalizeAddress(address);
    final now = _now();
    final health = _health.putIfAbsent(norm, _NodeHealth.new);
    final idx = math.min(health.backoffLevel, _backoffDurations.length - 1);
    health
      ..openUntil = now.add(_backoffDurations[idx])
      ..backoffLevel = math.min(
        health.backoffLevel + 1,
        _backoffDurations.length,
      );
    if (_activeAddress == norm) {
      _activeAddress = null;
    }
  }

  static bool isRetryableStatus(int? statusCode) {
    return statusCode == null ||
        statusCode == -1 ||
        statusCode == 408 ||
        statusCode == 429 ||
        statusCode >= 500;
  }

  List<ServerNodeStatus> getStatusList(
    List<String> addresses, {
    String? primary,
  }) {
    final now = _now();
    return addresses.map((addr) {
      final health = _health[addr];
      final ServerNodeHealthState state;
      if (health != null && health.isOpen(now)) {
        state = ServerNodeHealthState.open;
      } else if (health != null && health.backoffLevel > 0) {
        state = ServerNodeHealthState.recovering;
      } else {
        state = ServerNodeHealthState.available;
      }
      return ServerNodeStatus(
        address: addr,
        kind: getNodeKind(addr, primary: primary),
        active:
            addr == _activeAddress ||
            (_activeAddress == null && addr == addresses.firstOrNull),
        healthState: state,
        openUntil: health?.openUntil,
        backoffLevel: health?.backoffLevel ?? 0,
      );
    }).toList();
  }

  void reset() {
    _health.clear();
    _activeAddress = null;
  }
}
