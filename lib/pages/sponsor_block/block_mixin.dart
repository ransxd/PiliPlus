import 'dart:async' show StreamSubscription, Timer;
import 'dart:math' as math;

import 'package:PiliPlus/common/widgets/dialog/simple_dialog_option.dart';
import 'package:PiliPlus/common/widgets/progress_bar/segment_progress_bar.dart';
import 'package:PiliPlus/http/loading_state.dart';
import 'package:PiliPlus/http/sponsor_block.dart';
import 'package:PiliPlus/models/common/sponsor_block/action_type.dart';
import 'package:PiliPlus/models/common/sponsor_block/segment_model.dart';
import 'package:PiliPlus/models/common/sponsor_block/segment_type.dart';
import 'package:PiliPlus/models/common/sponsor_block/skip_type.dart';
import 'package:PiliPlus/models_new/sponsor_block/port_video.dart';
import 'package:PiliPlus/models_new/sponsor_block/segment_item.dart';
import 'package:PiliPlus/utils/duration_utils.dart';
import 'package:PiliPlus/utils/page_utils.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:easy_debounce/easy_throttle.dart';
import 'package:flutter/foundation.dart' show kDebugMode, visibleForTesting;
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';

class SponsorUndoItem {
  SponsorUndoItem({
    SegmentModel? segment,
    List<SegmentModel>? segments,
    required this.unskipMs,
    this.speedUpRate,
  }) : assert(
         (segments != null && segments.isNotEmpty) || segment != null,
         'Either segment or non-empty segments must be provided',
       ),
       segments = List.unmodifiable(
         segments != null && segments.isNotEmpty ? segments : [segment!],
       );

  final List<SegmentModel> segments;
  SegmentModel get segment => segments.first;
  final int unskipMs;
  final double? speedUpRate;
}

mixin BlockConfigMixin {
  late final pgcSkipType = Pref.pgcSkipType;
  late final enablePgcSkip = pgcSkipType != SkipType.disable;
  late final enableSponsorBlock = Pref.enableSponsorBlock;
  late final enableBlock = enableSponsorBlock || enablePgcSkip;
  late final blockColor = Pref.blockColor;
  late final blockLimit = Pref.blockLimit * 1000;
  late final blockSettings = Pref.blockSettings;
  late final enableSpeedUp = Pref.blockEnableSpeedUp;
  late final speedUpRate = Pref.blockSpeedUpRate;
  late final enableList = blockSettings
      .where((item) => item.second != SkipType.disable)
      .map((item) => item.first.name)
      .toSet();

  Color _getColor(SegmentType segment) => blockColor[segment.index];
}

mixin BlockMixin on GetxController {
  BlockConfigMixin get blockConfig;
  StreamSubscription<Duration>? _blockListener;
  StreamSubscription<Duration>? get blockListener => _blockListener;
  late final List<SegmentModel> _segmentList = <SegmentModel>[];
  late final RxList<Segment> segmentProgressList = <Segment>[].obs;

  Timer? _skipTimer;
  late final listKey = GlobalKey<AnimatedListState>();
  late final List<Object> listData = [];

  bool _isSBMuted = false;
  final Set<String> _activeMuteUuids = <String>{};
  final Set<String> _trackedUuids = <String>{};

  bool _isSkipInFlight = false;
  bool _isUnskipInFlight = false;
  int _skipGeneration = 0;
  String? _lastSkippedSegmentKey;
  int? _lastSkipStartMs;
  int? _lastSkipTargetMs;
  DateTime? _lastSkipAt;
  final Set<String> _tailSuppressedUuids = <String>{};
  final Set<String> _unskipProtectedKeys = <String>{};
  DateTime? _unskipProtectedUntil;

  bool _isSpeedUpActive = false;
  bool _isApplyingSpeedUp = false;
  bool _isRestoringSpeedUp = false;
  bool _speedUpRestoreRequested = false;
  int _speedUpGeneration = 0;
  double? _speedUpOriginalRate;
  double? _speedUpTargetRate;
  int _speedUpStartMs = 0;
  int _speedUpEndMs = 0;
  List<SegmentModel> _speedUpSegments = const [];
  SponsorUndoItem? _activeSpeedUpNotice;

  String? _currentBvid;
  int? _currentCid;

  static String _segmentKey(SegmentModel item) => item.uuid.isNotEmpty
      ? item.uuid
      : '${item.segmentType.name}:${item.segment.$1}-${item.segment.$2}';

  RxString? get videoLabel => null;
  Player? get player;
  bool get autoPlay;
  int? get timeLength;
  bool get preInitPlayer;
  int get currPosInMilliseconds;
  bool get isFullScreen => false;
  bool get isPlayerReadyForBlock => true;

  bool get isUgc;
  bool get isFileSource => false;
  late final isBlock = isUgc || !blockConfig.enablePgcSkip;

  int? get ownerMid => null;
  String? get ownerName => null;
  bool get isChannelWhitelisted =>
      isBlock && Pref.isBlockChannelWhitelisted(ownerMid);

  bool get isPlayerManuallyMuted => false;
  void setSponsorMuted(bool muted) =>
      player?.setProperty('mute', muted ? 'yes' : 'no');
  double get currentPlaybackSpeed => player?.state.rate ?? 1.0;
  Future<void>? setPlaybackSpeed(double speed) => player?.setRate(speed);
  int get videoDurationMs =>
      timeLength ?? player?.state.duration.inMilliseconds ?? 0;

  static double computeSpeedUpRate(double configuredRate, double currentRate) {
    final safeCurrent = currentRate > 0 ? currentRate : 1.0;
    if ((safeCurrent - configuredRate).abs() <= 0.05) {
      return (safeCurrent + configuredRate).clamp(1.5, 16.0);
    }
    return math.max(configuredRate, safeCurrent).clamp(1.5, 16.0);
  }

  static ({int endMs, List<SegmentModel> segments}) computeMergedSkipEnd(
    List<SegmentModel> sortedSegments,
    int startIndex, {
    int mergeGapMs = 500,
  }) {
    final first = sortedSegments[startIndex];
    var endMs = first.segment.$2;
    final merged = <SegmentModel>[first];
    var changed = true;
    while (changed) {
      changed = false;
      for (final candidate in sortedSegments) {
        if (merged.contains(candidate)) continue;
        if (candidate.actionType != ActionType.skip ||
            candidate.manualCancelled) {
          continue;
        }
        final autoEligible =
            candidate.skipType == SkipType.alwaysSkip ||
            (candidate.skipType == SkipType.skipOnce && !candidate.hasSkipped);
        if (!autoEligible) continue;
        if (candidate.segment.$1 <= endMs + mergeGapMs &&
            candidate.segment.$2 > endMs) {
          endMs = candidate.segment.$2;
          merged.add(candidate);
          changed = true;
        }
      }
    }
    return (endMs: endMs, segments: merged);
  }

  Future<void> querySponsorBlock({
    required String bvid,
    required int cid,
  }) async {
    _currentBvid = bvid;
    _currentCid = cid;
    resetBlock();

    final result = await SponsorBlock.getSkipSegments(bvid: bvid, cid: cid);
    if (isClosed) return;
    if (_currentBvid != bvid || _currentCid != cid) return;
    switch (result) {
      case Success<List<SegmentItemModel>>(:final response):
        handleSBData(response);
      case Error(:final code) when code != 404:
        if (kDebugMode) {
          result.toast();
        }
      default:
    }
  }

  void _rebuildSegmentProgressIfNeeded([num? durationHint]) {
    if (segmentProgressList.isNotEmpty || _segmentList.isEmpty) return;
    final duration =
        durationHint ?? timeLength ?? player?.state.duration.inMilliseconds;
    if (duration != null && duration > 0) {
      segmentProgressList.addAll(
        _segmentList.map((e) {
          final start = (e.segment.$1 / duration).clamp(0.0, 1.0);
          final end = (e.segment.$2 / duration).clamp(0.0, 1.0);
          return Segment(
            start: start,
            end: end,
            color: blockConfig._getColor(e.segmentType),
          );
        }),
      );
    }
  }

  Future<void> initSkip() async {
    if (isClosed) return;
    if (!isPlayerReadyForBlock) return;
    _rebuildSegmentProgressIfNeeded();
    if (_segmentList.isNotEmpty && player != null) {
      _blockListener?.cancel();
      _blockListener = player!.stream.position.listen(_onPosChanged);
      _onPosChanged(player!.state.position);
    }
  }

  bool get enableBlockToast => Pref.blockToast;
  bool get enableBlockTrack => Pref.blockTrack;

  void _trackViewed(SegmentModel item) {
    if (isBlock && enableBlockTrack && item.uuid.isNotEmpty) {
      if (_trackedUuids.add(item.uuid)) {
        SponsorBlock.viewedVideoSponsorTime(item.uuid);
      }
    }
  }

  void _restoreMuteState() {
    if (_isSBMuted) {
      _isSBMuted = false;
      _activeMuteUuids.clear();
      // Always clear mpv's sponsor mute flag; manual player mute uses volume=0
      // independently, so leaving mpv mute='yes' would permanently silence audio
      // after the user unmutes.
      setSponsorMuted(false);
    }
  }

  void _removeSpeedUpNotice() {
    final notice = _activeSpeedUpNotice;
    if (notice != null) {
      _activeSpeedUpNotice = null;
      final idx = listData.indexOf(notice);
      if (idx != -1) {
        onRemoveItem(idx, notice);
      }
    }
  }

  Future<void> _deactivateSpeedUp({
    required bool restoreRate,
    bool markManualCancelled = false,
  }) async {
    if (!_isSpeedUpActive) return;
    final wasApplying = _isApplyingSpeedUp;
    final originalRate = _speedUpOriginalRate;
    final segments = _speedUpSegments;
    ++_speedUpGeneration;
    _isSpeedUpActive = false;
    _isApplyingSpeedUp = false;
    _speedUpOriginalRate = null;
    _speedUpTargetRate = null;
    _speedUpStartMs = 0;
    _speedUpEndMs = 0;
    _speedUpSegments = const [];
    _removeSpeedUpNotice();

    if (markManualCancelled) {
      for (final seg in segments) {
        seg.manualCancelled = true;
      }
    }
    if (restoreRate && originalRate != null) {
      if (wasApplying) {
        // Defer restore until the in-flight setPlaybackSpeed(targetRate) settles,
        // avoiding a race where restore short-circuits before targetRate applies.
        _speedUpRestoreRequested = true;
        return;
      }
      _isRestoringSpeedUp = true;
      try {
        await setPlaybackSpeed(originalRate);
      } catch (e) {
        if (kDebugMode) debugPrint('failed to restore speed: $e');
      } finally {
        _isRestoringSpeedUp = false;
      }
    }
  }

  Future<void> _startSpeedUp(
    List<SegmentModel> segments,
    int startMs,
    int endMs,
  ) async {
    if (_isSpeedUpActive || _isApplyingSpeedUp || _isRestoringSpeedUp) return;
    final originalRate = currentPlaybackSpeed;
    final targetRate = computeSpeedUpRate(
      blockConfig.speedUpRate,
      originalRate,
    );

    final gen = ++_speedUpGeneration;
    _isSpeedUpActive = true;
    _isApplyingSpeedUp = true;
    _speedUpRestoreRequested = false;
    _speedUpOriginalRate = originalRate;
    _speedUpTargetRate = targetRate;
    _speedUpStartMs = startMs;
    _speedUpEndMs = endMs;
    _speedUpSegments = segments;

    try {
      await setPlaybackSpeed(targetRate);
    } catch (e) {
      if (kDebugMode) debugPrint('failed to set speedup rate: $e');
      _speedUpRestoreRequested = false;
      if (gen == _speedUpGeneration) {
        _isSpeedUpActive = false;
        _isApplyingSpeedUp = false;
        _speedUpOriginalRate = null;
        _speedUpTargetRate = null;
        _speedUpSegments = const [];
      }
      return;
    }

    if (gen == _speedUpGeneration) {
      _isApplyingSpeedUp = false;
    }

    if (isClosed || gen != _speedUpGeneration || !_isSpeedUpActive) {
      if (_speedUpRestoreRequested) {
        _speedUpRestoreRequested = false;
        _isRestoringSpeedUp = true;
        try {
          await setPlaybackSpeed(originalRate);
        } catch (e) {
          if (kDebugMode) debugPrint('failed to restore speed: $e');
        } finally {
          _isRestoringSpeedUp = false;
        }
      }
      return;
    }

    if (autoPlay && enableBlockToast) {
      _showBlockToast(
        '正在以 ${targetRate}x 倍速跳过${segments.first.segmentType.shortTitle}片段',
      );
    }

    final notice = SponsorUndoItem(
      segments: segments,
      unskipMs: startMs,
      speedUpRate: targetRate,
    );
    _activeSpeedUpNotice = notice;
    onAddItem(notice);
  }

  @visibleForTesting
  void onPosChangedForTest(Duration position) => _onPosChanged(position);

  @visibleForTesting
  SegmentModel segmentForTest(int index) => _segmentList[index];

  @visibleForTesting
  SponsorUndoItem? lastUndoItemForTest;

  void _onPosChanged(Duration position) {
    if (isClosed) return;
    if (isChannelWhitelisted) {
      _restoreMuteState();
      if (_isSpeedUpActive) {
        _deactivateSpeedUp(restoreRate: true);
      }
      return;
    }

    final msPos = position.inMilliseconds;
    final now = DateTime.now();

    if (_lastSkippedSegmentKey != null &&
        ((_lastSkipTargetMs != null && msPos >= _lastSkipTargetMs! - 200) ||
            (_lastSkipStartMs != null && msPos < _lastSkipStartMs! - 300))) {
      _lastSkippedSegmentKey = null;
      _lastSkipStartMs = null;
      _lastSkipTargetMs = null;
      _lastSkipAt = null;
    }

    if (_unskipProtectedKeys.isNotEmpty &&
        _unskipProtectedUntil != null &&
        now.isAfter(_unskipProtectedUntil!)) {
      _unskipProtectedKeys.clear();
      _unskipProtectedUntil = null;
    }

    // Reset manual cancellation, tail suppression, and skipManually visibility once appropriate.
    for (final item in _segmentList) {
      final key = _segmentKey(item);
      if (msPos < item.segment.$1 - 300) {
        _tailSuppressedUuids.remove(key);
      }
      if (!_isUnskipInFlight &&
          _unskipProtectedKeys.contains(key) &&
          msPos >= item.segment.$1 - 300 &&
          msPos < item.segment.$2) {
        _unskipProtectedKeys.remove(key);
      }
      if (!_isUnskipInFlight &&
          !_unskipProtectedKeys.contains(key) &&
          (msPos < item.segment.$1 - 300 || msPos >= item.segment.$2 + 500)) {
        item.manualCancelled = false;
      }
      if (item.skipType == SkipType.skipManually &&
          (msPos < item.segment.$1 || msPos >= item.segment.$2)) {
        item.hasSkipped = false;
      }
    }

    // 1. Handle active speed-up session.
    if (_isSpeedUpActive) {
      final targetRate = _speedUpTargetRate;
      if (!_isApplyingSpeedUp &&
          targetRate != null &&
          (currentPlaybackSpeed - targetRate).abs() > 0.12) {
        // User manually changed playback rate externally; keep user's choice.
        _deactivateSpeedUp(restoreRate: false, markManualCancelled: true);
      } else if (msPos >= _speedUpEndMs - 50) {
        final completedSegments = _speedUpSegments;
        _deactivateSpeedUp(restoreRate: true).then((_) {
          for (final seg in completedSegments) {
            if (seg.skipType == SkipType.skipOnce) {
              seg.hasSkipped = true;
            }
            _trackViewed(seg);
          }
        });
      } else if (msPos < _speedUpStartMs - 300 ||
          msPos > _speedUpEndMs + 1000) {
        _deactivateSpeedUp(restoreRate: true, markManualCancelled: true);
      }
    }

    // 2. Handle ActionType.mute segments independently (supports concurrent/nested mute).
    SegmentModel? activeAutoMute;
    for (final item in _segmentList) {
      if (item.actionType != ActionType.mute) continue;
      final key = _segmentKey(item);
      final inside = msPos >= item.segment.$1 && msPos < item.segment.$2;
      if (!inside) {
        _activeMuteUuids.remove(key);
        continue;
      }
      if (item.manualCancelled) {
        _activeMuteUuids.remove(key);
        continue;
      }
      switch (item.skipType) {
        case SkipType.alwaysSkip:
          activeAutoMute ??= item;
        case SkipType.skipOnce:
          if (!item.hasSkipped || _activeMuteUuids.contains(key)) {
            item.hasSkipped = true;
            _activeMuteUuids.add(key);
            activeAutoMute ??= item;
          }
        case SkipType.skipManually:
          if (_activeMuteUuids.contains(key)) {
            activeAutoMute ??= item;
          } else if (!item.hasSkipped) {
            item.hasSkipped = true;
            onAddItem(item);
          }
        default:
      }
    }

    if (activeAutoMute != null) {
      if (!_isSBMuted) {
        _isSBMuted = true;
        setSponsorMuted(true);
        if (autoPlay && enableBlockToast) {
          _showBlockToast('已静音${activeAutoMute.segmentType.shortTitle}片段');
        }
        _trackViewed(activeAutoMute);
      }
    } else if (_isSBMuted) {
      _restoreMuteState();
      if (autoPlay && enableBlockToast) {
        _showBlockToast('已恢复声音');
      }
    }

    // 3. Handle ActionType.skip segments when not currently skipping/unskipping/speeding up.
    if (_isSpeedUpActive ||
        _isApplyingSpeedUp ||
        _isRestoringSpeedUp ||
        _isSkipInFlight ||
        _isUnskipInFlight) {
      return;
    }

    for (int i = 0; i < _segmentList.length; i++) {
      final item = _segmentList[i];
      if (item.actionType != ActionType.skip) continue;
      if (msPos < item.segment.$1 || msPos >= item.segment.$2) continue;

      switch (item.skipType) {
        case SkipType.alwaysSkip:
        case SkipType.skipOnce:
          if (item.manualCancelled) continue;
          if (item.skipType == SkipType.skipOnce && item.hasSkipped) continue;
          final key = _segmentKey(item);
          if (_tailSuppressedUuids.contains(key)) continue;
          if (_lastSkippedSegmentKey == key &&
              _lastSkipAt != null &&
              now.difference(_lastSkipAt!) <
                  const Duration(milliseconds: 1200)) {
            continue;
          }
          final merged = computeMergedSkipEnd(_segmentList, i);
          final durMs = videoDurationMs;
          final targetMs = durMs > 0 && merged.endMs > durMs
              ? durMs
              : merged.endMs;
          if (blockConfig.enableSpeedUp && (targetMs - msPos) >= 500) {
            _startSpeedUp(merged.segments, msPos, targetMs);
          } else {
            for (final seg in merged.segments) {
              seg.hasSkipped = true;
            }
            if (durMs > 0 && targetMs >= durMs - 500) {
              for (final seg in merged.segments) {
                _tailSuppressedUuids.add(_segmentKey(seg));
              }
            }
            onSkip(
              item,
              targetMs: targetMs,
              unskipMs: msPos,
              mergedSegments: merged.segments,
            );
          }
          return;
        case SkipType.skipManually:
          if (!item.hasSkipped) {
            item.hasSkipped = true;
            onAddItem(item);
          }
          return;
        default:
      }
    }
  }

  void handleSBData(List<SegmentItemModel> list) {
    if (isClosed) return;

    if (list.isNotEmpty) {
      try {
        final duration = list.first.videoDuration ?? timeLength;
        for (final item in list) {
          if (blockConfig.enableList.contains(item.category) &&
              item.segment.length >= 2 &&
              item.segment[1] >= item.segment[0]) {
            final segmentModel = SegmentModel.tryFromItemModel(
              item,
              isBlock ? blockConfig : null,
            );
            if (segmentModel == null) continue;
            if (segmentModel.segment == const (0, 0) && videoLabel != null) {
              final label = videoLabel!;
              label.value +=
                  '${label.value.isNotEmpty ? '/' : ''}${segmentModel.segmentType.title}';
            }
            _segmentList.add(segmentModel);
          }
        }
        _segmentList.sort();

        _rebuildSegmentProgressIfNeeded(duration);

        if (_blockListener == null &&
            player != null &&
            isPlayerReadyForBlock &&
            (autoPlay || preInitPlayer)) {
          initSkip();
        }
      } catch (e) {
        if (kDebugMode) debugPrint('failed to parse sponsorblock: $e');
      }
    }
  }

  void onAddItem(Object item) {
    if (listKey.currentState == null) return;
    if (listData.contains(item)) return;
    listData.insert(0, item);
    listKey.currentState?.insertItem(0);
    _skipTimer ??= Timer.periodic(const Duration(seconds: 4), (_) {
      if (listData.isNotEmpty) {
        onRemoveItem(listData.length - 1, listData.last);
      }
    });
  }

  void onRemoveItem(int index, Object item) {
    if (index < 0 || index >= listData.length) return;
    EasyThrottle.throttle(
      'onRemoveItem',
      const Duration(milliseconds: 500),
      () {
        try {
          if (index < 0 || index >= listData.length) return;
          listData.removeAt(index);
          if (listData.isEmpty) {
            _stopSkipTimer();
          }
          listKey.currentState?.removeItem(
            index,
            (context, animation) => buildItem(item, animation),
          );
        } catch (_) {}
      },
    );
  }

  Widget buildItem(Object item, Animation<double> animation) =>
      throw UnimplementedError();

  void _stopSkipTimer() {
    if (_skipTimer != null) {
      _skipTimer!.cancel();
      _skipTimer = null;
    }
  }

  Future<void>? seekTo(Duration duration);

  void _skipToast(
    SegmentModel item, {
    List<SegmentModel>? mergedSegments,
  }) {
    if (autoPlay && enableBlockToast) {
      _showBlockToast('已跳过${item.segmentType.shortTitle}片段');
    }
    if (mergedSegments != null) {
      for (final seg in mergedSegments) {
        _trackViewed(seg);
      }
    } else {
      _trackViewed(item);
    }
  }

  Future<void> onSkip(
    SegmentModel item, {
    bool isSkip = true,
    int? targetMs,
    int? unskipMs,
    List<SegmentModel>? mergedSegments,
  }) async {
    final destMs = targetMs ?? item.segment.$2;
    final gen = ++_skipGeneration;
    final key = _segmentKey(item);
    _isSkipInFlight = true;
    try {
      await seekTo(Duration(milliseconds: destMs));
      if (isClosed || gen != _skipGeneration) return;
      _lastSkippedSegmentKey = key;
      _lastSkipStartMs = item.segment.$1;
      _lastSkipTargetMs = destMs;
      _lastSkipAt = DateTime.now();
      if (isSkip) {
        _skipToast(item, mergedSegments: mergedSegments);
        if (unskipMs != null &&
            item.actionType == ActionType.skip &&
            (item.skipType == SkipType.alwaysSkip ||
                item.skipType == SkipType.skipOnce)) {
          final undoItem = SponsorUndoItem(
            segments: mergedSegments ?? [item],
            unskipMs: unskipMs,
          );
          lastUndoItemForTest = undoItem;
          onAddItem(undoItem);
        }
      } else {
        _showBlockToast('已跳至${item.segmentType.shortTitle}');
      }
    } catch (e) {
      if (isClosed || gen != _skipGeneration) return;
      _lastSkippedSegmentKey = key;
      _lastSkipStartMs = item.segment.$1;
      _lastSkipTargetMs = destMs;
      _lastSkipAt = DateTime.now();
      if (kDebugMode) debugPrint('failed to skip: $e');
      if (isSkip) {
        _showBlockToast('${item.segmentType.shortTitle}片段跳过失败');
      } else {
        _showBlockToast('跳转失败');
      }
    } finally {
      if (gen == _skipGeneration) {
        _isSkipInFlight = false;
      }
    }
  }

  Future<void> unskipSegment(SponsorUndoItem undoItem) async {
    if (undoItem.speedUpRate != null) {
      await _deactivateSpeedUp(restoreRate: true, markManualCancelled: true);
      _showBlockToast('已取消倍速跳过');
      return;
    }
    final gen = ++_skipGeneration;
    _isUnskipInFlight = true;
    _isSkipInFlight = false;
    _lastSkippedSegmentKey = null;
    _lastSkipStartMs = null;
    _lastSkipTargetMs = null;
    _lastSkipAt = null;
    for (final seg in undoItem.segments) {
      seg.manualCancelled = true;
      _tailSuppressedUuids.remove(_segmentKey(seg));
    }
    try {
      await seekTo(Duration(milliseconds: undoItem.unskipMs));
      if (isClosed || gen != _skipGeneration) return;
      for (final seg in undoItem.segments) {
        seg.manualCancelled = true;
        _unskipProtectedKeys.add(_segmentKey(seg));
      }
      _unskipProtectedUntil = DateTime.now().add(
        const Duration(milliseconds: 1200),
      );
      _showBlockToast('已撤销跳过');
    } catch (e) {
      if (kDebugMode) debugPrint('failed to unskip: $e');
    } finally {
      if (gen == _skipGeneration) {
        _isUnskipInFlight = false;
      }
    }
  }

  void onManualMuteToggle(SegmentModel item) {
    final key = _segmentKey(item);
    if (_isSBMuted) {
      item.manualCancelled = true;
      _restoreMuteState();
      _showBlockToast('已取消静音');
    } else {
      item.manualCancelled = false;
      _isSBMuted = true;
      _activeMuteUuids.add(key);
      setSponsorMuted(true);
      _showBlockToast('已静音${item.segmentType.shortTitle}片段');
      _trackViewed(item);
    }
  }

  void _showBlockToast(String msg) {
    if (!enableBlockToast) return;
    SmartDialog.showToast(
      msg,
      alignment: isFullScreen ? const Alignment(0, 0.7) : null,
    );
  }

  void _showVoteDialog(SegmentModel segment) {
    showDialog(
      context: Get.context!,
      builder: (context) => SimpleDialog(
        clipBehavior: .hardEdge,
        contentPadding: const .symmetric(vertical: 10),
        children: [
          DialogOption(
            child: const Text('赞成票', style: TextStyle(fontSize: 14)),
            onPressed: () {
              Get.back();
              _doVote(segment.uuid, 1);
            },
          ),
          DialogOption(
            child: const Text('反对票', style: TextStyle(fontSize: 14)),
            onPressed: () {
              Get.back();
              _doVote(segment.uuid, 0);
            },
          ),
          DialogOption(
            child: const Text('更改类别', style: TextStyle(fontSize: 14)),
            onPressed: () {
              Get.back();
              _showCategoryDialog(segment);
            },
          ),
        ],
      ),
    );
  }

  void _doVote(String uuid, int type) => SponsorBlock.voteOnSponsorTime(
    uuid: uuid,
    type: type,
  ).then((i) => SmartDialog.showToast(i.isSuccess ? '投票成功' : '投票失败: $i'));

  void _showCategoryDialog(SegmentModel segment) {
    showDialog(
      context: Get.context!,
      builder: (context) => SimpleDialog(
        clipBehavior: .hardEdge,
        contentPadding: const .symmetric(vertical: 10),
        children: SegmentType.values
            .map(
              (item) => ListTile(
                dense: true,
                onTap: () {
                  Get.back();
                  SponsorBlock.voteOnSponsorTime(
                    uuid: segment.uuid,
                    category: item,
                  ).then((i) {
                    SmartDialog.showToast(
                      '类别更改${i.isSuccess ? '成功' : '失败: $i'}',
                    );
                  });
                },
                title: Text.rich(
                  TextSpan(
                    children: [
                      WidgetSpan(
                        alignment: PlaceholderAlignment.middle,
                        child: Container(
                          height: 10,
                          width: 10,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: blockConfig._getColor(item),
                          ),
                        ),
                        style: const TextStyle(fontSize: 14, height: 1),
                      ),
                      TextSpan(
                        text: ' ${item.title}',
                        style: const TextStyle(fontSize: 14, height: 1),
                      ),
                    ],
                  ),
                ),
              ),
            )
            .toList(),
      ),
    );
  }

  Future<void> showPortVideoDialog({
    required BuildContext context,
    required String bvid,
    required int cid,
    required int videoDurationSec,
    String? candidateYtbId,
    String? sourceUrl,
    VoidCallback? onSegmentsUpdated,
  }) async {
    SmartDialog.showLoading();
    final res = await SponsorBlock.getPortVideo(bvid: bvid, cid: cid);
    SmartDialog.dismiss();

    if (!context.mounted) return;

    if (res case Success<PortVideoModel>(:final response)) {
      await _showBoundPortVideoDialog(
        context: context,
        portVideo: response,
        bvid: bvid,
        cid: cid,
        sourceUrl: sourceUrl,
        onSegmentsUpdated: onSegmentsUpdated,
      );
      return;
    }

    if (res case Error(:final code) when code == 404) {
      if (candidateYtbId == null || candidateYtbId.isEmpty) {
        SmartDialog.showToast('当前视频暂未绑定搬运源');
        return;
      }
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('空降助手：搬运视频同步'),
          content: Text('是否将该视频绑定到此 YouTube 视频 ($candidateYtbId)？'),
          actions: [
            if (sourceUrl != null)
              TextButton(
                onPressed: () {
                  Get.back(result: false);
                  PageUtils.handleWebview(sourceUrl);
                },
                child: const Text('打开链接'),
              ),
            TextButton(
              onPressed: () => Get.back(result: false),
              child: Text(
                '取消',
                style: TextStyle(color: ColorScheme.of(context).outline),
              ),
            ),
            TextButton(
              onPressed: () => Get.back(result: true),
              child: const Text('确认绑定'),
            ),
          ],
        ),
      );
      if (confirmed == true) {
        SmartDialog.showLoading();
        final postRes = await SponsorBlock.postPortVideo(
          bvid: bvid,
          cid: cid,
          ytbId: candidateYtbId,
          videoDuration: videoDurationSec,
        );
        SmartDialog.dismiss();
        if (postRes.isSuccess) {
          SmartDialog.showToast('提交搬运视频成功');
          onSegmentsUpdated?.call();
        } else {
          SmartDialog.showToast('提交搬运视频失败: $postRes');
        }
      }
      return;
    }

    SmartDialog.showToast('查询搬运视频失败: $res');
  }

  Future<void> _showBoundPortVideoDialog({
    required BuildContext context,
    required PortVideoModel portVideo,
    required String bvid,
    required int cid,
    String? sourceUrl,
    VoidCallback? onSegmentsUpdated,
  }) {
    final ytbUrl = 'https://www.youtube.com/watch?v=${portVideo.ytbId}';
    return showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('空降助手：搬运视频信息'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 8,
          children: [
            SelectableText('YouTube ID: ${portVideo.ytbId}'),
            Text(
              '投票数: ${portVideo.votes}${portVideo.locked ? '（已锁定）' : ''}',
              style: TextStyle(
                color: ColorScheme.of(dialogContext).outline,
                fontSize: 13,
              ),
            ),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: () async {
                    final r = await SponsorBlock.votePortVideo(
                      uuid: portVideo.uuid,
                      bvid: bvid,
                      type: 1,
                    );
                    SmartDialog.showToast(
                      r.isSuccess ? '赞成投票成功' : '投票失败: $r',
                    );
                  },
                  icon: const Icon(Icons.thumb_up_outlined, size: 16),
                  label: const Text('赞成'),
                ),
                OutlinedButton.icon(
                  onPressed: () async {
                    final r = await SponsorBlock.votePortVideo(
                      uuid: portVideo.uuid,
                      bvid: bvid,
                      type: 0,
                    );
                    SmartDialog.showToast(
                      r.isSuccess ? '反对投票成功' : '投票失败: $r',
                    );
                  },
                  icon: const Icon(Icons.thumb_down_outlined, size: 16),
                  label: const Text('反对'),
                ),
                OutlinedButton.icon(
                  onPressed: () async {
                    SmartDialog.showLoading();
                    final r = await SponsorBlock.updatePortedSegments(
                      bvid: bvid,
                      cid: cid,
                      uuid: portVideo.uuid,
                    );
                    SmartDialog.dismiss();
                    if (r.isSuccess) {
                      SmartDialog.showToast('同步搬运片段成功');
                      if (dialogContext.mounted) {
                        Get.back();
                      }
                      onSegmentsUpdated?.call();
                    } else {
                      SmartDialog.showToast('同步失败: $r');
                    }
                  },
                  icon: const Icon(Icons.sync, size: 16),
                  label: const Text('同步片段'),
                ),
              ],
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () {
              Get.back();
              PageUtils.handleWebview(sourceUrl ?? ytbUrl);
            },
            child: const Text('打开原视频'),
          ),
          TextButton(
            onPressed: Get.back,
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  Future<void> onReloadSponsorBlock() async {}

  void showSBDetail() {
    final mid = ownerMid;
    final upName = ownerName;
    final canWhitelist = isBlock && mid != null && mid > 0;
    final bvid = _currentBvid;
    final cid = _currentCid;
    showDialog(
      context: Get.context!,
      builder: (context) => SimpleDialog(
        clipBehavior: .hardEdge,
        contentPadding: const .symmetric(vertical: 10),
        children: [
          if (canWhitelist)
            Builder(
              builder: (tileContext) {
                final whitelisted = Pref.isBlockChannelWhitelisted(mid);
                return ListTile(
                  dense: true,
                  leading: Icon(
                    whitelisted
                        ? Icons.verified_user
                        : Icons.verified_user_outlined,
                    size: 20,
                  ),
                  title: Text(
                    whitelisted ? '已加入白名单（点击移除）' : '将该 UP 主加入白名单',
                    style: const TextStyle(fontSize: 14),
                  ),
                  subtitle: upName != null && upName.isNotEmpty
                      ? Text(upName, style: const TextStyle(fontSize: 12))
                      : null,
                  onTap: () async {
                    final next = !whitelisted;
                    await Pref.setBlockChannelWhitelisted(
                      mid,
                      upName ?? '',
                      whitelisted: next,
                    );
                    SmartDialog.showToast(next ? '已将该 UP 主加入白名单' : '已移出白名单');
                    if (next) {
                      _restoreMuteState();
                      await _deactivateSpeedUp(restoreRate: true);
                    }
                    if (tileContext.mounted) {
                      (tileContext as Element).markNeedsBuild();
                    }
                  },
                );
              },
            ),
          if (isUgc && isBlock && bvid != null && cid != null)
            ListTile(
              dense: true,
              leading: const Icon(Icons.link, size: 20),
              title: const Text('搬运视频绑定信息', style: TextStyle(fontSize: 14)),
              onTap: () {
                Get.back();
                showPortVideoDialog(
                  context: Get.context!,
                  bvid: bvid,
                  cid: cid,
                  videoDurationSec: (videoDurationMs / 1000).round(),
                  onSegmentsUpdated: onReloadSponsorBlock,
                );
              },
            ),
          ..._segmentList.map(
            (item) => ListTile(
              onTap: () {
                Get.back();
                if (isBlock) {
                  _showVoteDialog(item);
                }
              },
              dense: true,
              title: Text.rich(
                TextSpan(
                  children: [
                    WidgetSpan(
                      alignment: PlaceholderAlignment.middle,
                      child: Container(
                        height: 10,
                        width: 10,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: blockConfig._getColor(item.segmentType),
                        ),
                      ),
                      style: const TextStyle(fontSize: 14, height: 1),
                    ),
                    TextSpan(
                      text:
                          ' ${item.segmentType.title}${item.actionType == ActionType.mute ? ' [${item.actionType.title}]' : ''}',
                      style: const TextStyle(fontSize: 14, height: 1),
                    ),
                  ],
                ),
              ),
              contentPadding: const EdgeInsets.only(left: 16, right: 8),
              subtitle: Text(
                '${DurationUtils.formatDuration(item.segment.$1 / 1000)} 至 ${DurationUtils.formatDuration(item.segment.$2 / 1000)}',
                style: const TextStyle(fontSize: 13),
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    item.skipType.label,
                    style: const TextStyle(fontSize: 13),
                  ),
                  if (item.segment.$2 != 0)
                    SizedBox(
                      width: 36,
                      height: 36,
                      child: IconButton(
                        tooltip: item.skipType == SkipType.showOnly
                            ? '跳至此片段'
                            : '跳过此片段',
                        onPressed: () {
                          Get.back();
                          onSkip(
                            item,
                            isSkip: item.skipType != SkipType.showOnly,
                          );
                        },
                        style: IconButton.styleFrom(
                          padding: EdgeInsets.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        icon: Icon(
                          item.skipType == SkipType.showOnly
                              ? Icons.my_location
                              : MdiIcons.debugStepOver,
                          size: 18,
                          color: ColorScheme.of(
                            context,
                          ).onSurface.withValues(alpha: 0.7),
                        ),
                      ),
                    )
                  else
                    const SizedBox(width: 10),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  void cancelBlockListener() {
    if (_blockListener != null) {
      _blockListener!.cancel();
      _blockListener = null;
    }
    _restoreMuteState();
    _deactivateSpeedUp(restoreRate: true);
  }

  void resetBlock() {
    cancelBlockListener();
    ++_skipGeneration;
    _isSkipInFlight = false;
    _isUnskipInFlight = false;
    _lastSkippedSegmentKey = null;
    _lastSkipStartMs = null;
    _lastSkipTargetMs = null;
    _lastSkipAt = null;
    _tailSuppressedUuids.clear();
    _unskipProtectedKeys.clear();
    _unskipProtectedUntil = null;
    lastUndoItemForTest = null;
    videoLabel?.value = '';
    _segmentList.clear();
    segmentProgressList.clear();
    _trackedUuids.clear();
    _activeMuteUuids.clear();
  }

  Duration? getFirstSegment([int pos = 0]) {
    if (isChannelWhitelisted) return null;
    final initialPos = pos;
    for (final i in _segmentList..sort()) {
      if (i.actionType != ActionType.skip) continue;
      final (start, end) = i.segment;
      if (start == end) {
        continue;
      } else if (start - pos < 100 && end > pos) {
        if (switch (i.skipType) {
          .alwaysSkip => true,
          .skipOnce => !i.hasSkipped,
          _ => false,
        }) {
          _skipToast(i);
          i.hasSkipped = true;
          pos = math.max(pos, end);
        }
      } else if (start - pos >= 100) {
        break;
      }
    }
    if (pos != initialPos) {
      return Duration(milliseconds: pos);
    }
    return null;
  }

  @override
  void onClose() {
    _stopSkipTimer();
    if (blockConfig.enableBlock) {
      resetBlock();
    }
    super.onClose();
  }
}
