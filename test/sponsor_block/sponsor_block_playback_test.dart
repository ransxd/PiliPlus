import 'dart:async';

import 'package:PiliPlus/common/widgets/pair.dart';
import 'package:PiliPlus/http/sponsor_block.dart';
import 'package:PiliPlus/models/common/sponsor_block/action_type.dart';
import 'package:PiliPlus/models/common/sponsor_block/segment_model.dart';
import 'package:PiliPlus/models/common/sponsor_block/segment_type.dart';
import 'package:PiliPlus/models/common/sponsor_block/skip_type.dart';
import 'package:PiliPlus/models_new/sponsor_block/port_video.dart';
import 'package:PiliPlus/models_new/sponsor_block/segment_item.dart';
import 'package:PiliPlus/pages/sponsor_block/block_mixin.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:media_kit/media_kit.dart';

class _TestBlockConfig with BlockConfigMixin {
  _TestBlockConfig({
    this.testEnableSpeedUp = false,
    this.testSpeedUpRate = 4.0,
    this.testBlockLimit = 0.0,
    List<Pair<SegmentType, SkipType>>? settings,
  }) : _settings =
           settings ??
           SegmentType.values
               .map(
                 (e) => Pair(
                   first: e,
                   second:
                       e == SegmentType.sponsor || e == SegmentType.jumpscare
                       ? SkipType.alwaysSkip
                       : SkipType.skipOnce,
                 ),
               )
               .toList();

  final bool testEnableSpeedUp;
  final double testSpeedUpRate;
  final double testBlockLimit;
  final List<Pair<SegmentType, SkipType>> _settings;

  @override
  SkipType get pgcSkipType => SkipType.disable;

  @override
  bool get enablePgcSkip => false;

  @override
  bool get enableSponsorBlock => true;

  @override
  bool get enableBlock => true;

  @override
  List<Color> get blockColor => SegmentType.values.map((e) => e.color).toList();

  @override
  double get blockLimit => testBlockLimit * 1000;

  @override
  List<Pair<SegmentType, SkipType>> get blockSettings => _settings;

  @override
  bool get enableSpeedUp => testEnableSpeedUp;

  @override
  double get speedUpRate => testSpeedUpRate;

  @override
  Set<String> get enableList => blockSettings
      .where((item) => item.second != SkipType.disable)
      .map((item) => item.first.name)
      .toSet();
}

class _TestBlockController extends GetxController with BlockMixin {
  _TestBlockController(this._config);

  final _TestBlockConfig _config;
  final List<int> seekHistory = [];
  final List<bool> muteHistory = [];
  final List<double> speedHistory = [];
  double fakeSpeed = 1.0;
  bool fakeMuted = false;
  bool fakeWhitelisted = false;
  bool fakeManualMuted = false;
  bool fakePlayerReady = true;
  int? fakeDurationMs = 120000;
  int fakePosMs = 0;

  Completer<void>? pendingSeekCompleter;
  Completer<void>? pendingSpeedCompleter;
  int? clampSeekMaxMs;

  @override
  BlockConfigMixin get blockConfig => _config;

  @override
  Player? get player => null;

  @override
  bool get autoPlay => false; // disables SmartDialog toast in headless unit tests

  @override
  int? get timeLength => fakeDurationMs;

  @override
  bool get preInitPlayer => false;

  @override
  bool get isPlayerReadyForBlock => fakePlayerReady;

  @override
  int get currPosInMilliseconds => fakePosMs;

  @override
  bool get isUgc => true;

  @override
  bool get isChannelWhitelisted => fakeWhitelisted;

  @override
  bool get isPlayerManuallyMuted => fakeManualMuted;

  @override
  bool get enableBlockToast => false;

  @override
  bool get enableBlockTrack => false;

  @override
  Future<void> setSponsorMuted(bool muted) async {
    fakeMuted = muted;
    muteHistory.add(muted);
  }

  @override
  double get currentPlaybackSpeed => fakeSpeed;

  @override
  Future<void> setPlaybackSpeed(double speed) async {
    speedHistory.add(speed);
    final pending = pendingSpeedCompleter;
    if (pending != null && !pending.isCompleted) {
      await pending.future;
    }
    fakeSpeed = speed;
  }

  @override
  Future<void> seekTo(Duration duration) async {
    final target =
        clampSeekMaxMs != null && duration.inMilliseconds > clampSeekMaxMs!
        ? clampSeekMaxMs!
        : duration.inMilliseconds;
    seekHistory.add(duration.inMilliseconds);
    final pending = pendingSeekCompleter;
    if (pending != null && !pending.isCompleted) {
      await pending.future;
    }
    fakePosMs = target;
  }

  @override
  Widget buildItem(Object item, Animation<double> animation) =>
      const SizedBox.shrink();

  void emitPositionMs(int ms) {
    // Mirror _onPosChanged logic through exposed test hook
    handlePositionForTest(Duration(milliseconds: ms));
  }
}

extension on BlockMixin {
  void handlePositionForTest(Duration position) {
    onPosChangedForTest(position);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('SponsorBlock models & helpers', () {
    test('videoIdHashPrefix produces 4-char sha256 prefix', () {
      expect(SponsorBlock.videoIdHashPrefix('BV1bY4y1v7Mb'), '7520');
    });

    test('SegmentItemModel.fromJson accepts integer cid safely', () {
      final item = SegmentItemModel.fromJson({
        'cid': 987654321,
        'category': 'sponsor',
        'actionType': 'skip',
        'segment': [1.5, 12.25],
        'UUID': 'cid-int-1',
        'videoDuration': 120,
      });
      expect(item.cid, '987654321');
      expect(item.segment, [1500, 12250]);
    });

    test('PortVideoModel parses server payload', () {
      final model = PortVideoModel.fromJson({
        'bvID': 'BV1abc',
        'cid': 123456,
        'ytbID': 'dQw4w9WgXcQ',
        'UUID': 'uuid-1',
        'votes': 5,
        'locked': 1,
      });
      expect(model.bvid, 'BV1abc');
      expect(model.cid, '123456');
      expect(model.ytbId, 'dQw4w9WgXcQ');
      expect(model.uuid, 'uuid-1');
      expect(model.votes, 5);
      expect(model.locked, isTrue);
    });

    test(
      'SegmentModel.tryFromItemModel handles mute, unknown category, and blockLimit',
      () {
        final config = _TestBlockConfig(testBlockLimit: 2.0);
        final unknown = SegmentModel.tryFromItemModel(
          SegmentItemModel(
            category: 'future_category',
            segment: [1000, 5000],
            uuid: 'u0',
          ),
          config,
        );
        expect(unknown, isNull);

        final jumpscare = SegmentModel.tryFromItemModel(
          SegmentItemModel(
            category: 'jumpscare',
            actionType: 'mute',
            segment: [10000, 15000],
            uuid: 'u1',
          ),
          config,
        )!;
        expect(jumpscare.actionType, ActionType.mute);
        expect(jumpscare.skipType, SkipType.alwaysSkip);

        final tooShort = SegmentModel.tryFromItemModel(
          SegmentItemModel(
            category: 'sponsor',
            actionType: 'skip',
            segment: [1000, 2000],
            uuid: 'u2',
          ),
          config,
        )!;
        expect(tooShort.skipType, SkipType.showOnly);
      },
    );

    test('computeSpeedUpRate matches BSB rate stacking and clamping', () {
      expect(BlockMixin.computeSpeedUpRate(2.0, 1.0), 2.0);
      expect(BlockMixin.computeSpeedUpRate(2.0, 2.0), 4.0);
      expect(BlockMixin.computeSpeedUpRate(4.0, 1.5), 4.0);
      expect(BlockMixin.computeSpeedUpRate(16.0, 16.0), 16.0);
    });

    test(
      'computeMergedSkipEnd merges overlapping and adjacent skip segments',
      () {
        final segments = [
          SegmentModel(
            uuid: '1',
            segmentType: SegmentType.sponsor,
            segment: (10000, 20000),
            skipType: SkipType.alwaysSkip,
            actionType: ActionType.skip,
          ),
          SegmentModel(
            uuid: '2',
            segmentType: SegmentType.selfpromo,
            segment: (20300, 25000),
            skipType: SkipType.skipOnce,
            actionType: ActionType.skip,
          ),
          SegmentModel(
            uuid: '3',
            segmentType: SegmentType.jumpscare,
            segment: (24000, 27000),
            skipType: SkipType.alwaysSkip,
            actionType: ActionType.mute,
          ),
          SegmentModel(
            uuid: '4',
            segmentType: SegmentType.intro,
            segment: (30000, 35000),
            skipType: SkipType.alwaysSkip,
            actionType: ActionType.skip,
          ),
        ];

        final merged = BlockMixin.computeMergedSkipEnd(segments, 0);
        expect(merged.endMs, 25000);
        expect(merged.segments.map((e) => e.uuid).toList(), ['1', '2']);
      },
    );
  });

  group('BlockMixin playback engine', () {
    test('auto-skips opening and overlapping sponsor segments', () {
      final ctr = _TestBlockController(_TestBlockConfig())
        ..handleSBData([
          SegmentItemModel(
            category: 'sponsor',
            actionType: 'skip',
            segment: [0, 10000],
            uuid: 's0',
            videoDuration: 120000,
          ),
          SegmentItemModel(
            category: 'sponsor',
            actionType: 'skip',
            segment: [20000, 30000],
            uuid: 's1',
            videoDuration: 120000,
          ),
          SegmentItemModel(
            category: 'selfpromo',
            actionType: 'skip',
            segment: [29800, 35000],
            uuid: 's2',
            videoDuration: 120000,
          ),
        ]);

      expect(ctr.getFirstSegment(), const Duration(milliseconds: 10000));
      ctr.emitPositionMs(20500);
      expect(ctr.seekHistory, [35000]);
    });

    test(
      'alwaysSkip deduplicates in-flight async seeks and stale post-seek ticks',
      () async {
        final seekCompleter = Completer<void>();
        final ctr = _TestBlockController(_TestBlockConfig())
          ..pendingSeekCompleter = seekCompleter
          ..handleSBData([
            SegmentItemModel(
              category: 'sponsor',
              actionType: 'skip',
              segment: [10000, 20000],
              uuid: 'dedup-1',
              videoDuration: 120000,
            ),
          ])
          // Multiple ticks while seekTo is still buffering.
          ..emitPositionMs(10100)
          ..emitPositionMs(10200)
          ..emitPositionMs(10300);
        expect(ctr.seekHistory, [20000]);

        // Complete the seek; an immediate stale tick before player position updates should not re-seek.
        seekCompleter.complete();
        ctr.pendingSeekCompleter = null;
        await Future<void>.delayed(Duration.zero);
        ctr.emitPositionMs(10400);
        expect(ctr.seekHistory, [20000]);

        // Once playback reaches destination and user later re-enters segment, alwaysSkip fires again.
        ctr
          ..emitPositionMs(20000)
          ..emitPositionMs(10200);
        expect(ctr.seekHistory, [20000, 20000]);
      },
    );

    test(
      'tail-end alwaysSkip segment does not infinite-loop when player clamps seek below end',
      () async {
        final ctr = _TestBlockController(_TestBlockConfig())
          ..fakeDurationMs = 120000
          ..clampSeekMaxMs = 119800
          ..handleSBData([
            SegmentItemModel(
              category: 'sponsor',
              actionType: 'skip',
              segment: [110000, 120000],
              uuid: 'tail-1',
              videoDuration: 120000,
            ),
          ])
          ..emitPositionMs(110200);
        await Future<void>.delayed(Duration.zero);
        expect(ctr.seekHistory, [120000]);
        expect(ctr.fakePosMs, 119800);

        // Player stays clamped inside [110s, 120s); must NOT loop-seek.
        ctr
          ..emitPositionMs(119800)
          ..emitPositionMs(119900);
        await Future<void>.delayed(Duration.zero);
        expect(ctr.seekHistory, [120000]);

        // Seeking well before segment clears suppression so re-entry skips again.
        ctr
          ..emitPositionMs(50000)
          ..emitPositionMs(110500);
        await Future<void>.delayed(Duration.zero);
        expect(ctr.seekHistory, [120000, 120000]);
      },
    );

    test(
      'ActionType.mute mutes on entry and unmutes on exit without seeking',
      () {
        final ctr = _TestBlockController(_TestBlockConfig())
          ..handleSBData([
            SegmentItemModel(
              category: 'jumpscare',
              actionType: 'mute',
              segment: [10000, 15000],
              uuid: 'm1',
              videoDuration: 120000,
            ),
          ])
          ..emitPositionMs(10200);
        expect(ctr.fakeMuted, isTrue);
        expect(ctr.seekHistory, isEmpty);

        ctr.emitPositionMs(14900);
        expect(ctr.fakeMuted, isTrue);

        ctr.emitPositionMs(15000);
        expect(ctr.fakeMuted, isFalse);
        expect(ctr.muteHistory, [true, false]);
      },
    );

    test(
      'manual mute segment stays muted across subsequent ticks until exit',
      () {
        final settings = SegmentType.values
            .map(
              (e) => Pair(
                first: e,
                second: e == SegmentType.jumpscare
                    ? SkipType.skipManually
                    : SkipType.skipOnce,
              ),
            )
            .toList();
        final ctr = _TestBlockController(_TestBlockConfig(settings: settings))
          ..handleSBData([
            SegmentItemModel(
              category: 'jumpscare',
              actionType: 'mute',
              segment: [10000, 15000],
              uuid: 'mm1',
              videoDuration: 120000,
            ),
          ])
          // Entering manual mute does not auto-mute.
          ..emitPositionMs(10100);
        expect(ctr.fakeMuted, isFalse);

        // User taps manual mute button; must remain muted on subsequent ticks.
        ctr.onManualMuteToggle(ctr.segmentForTest(0));
        expect(ctr.fakeMuted, isTrue);

        ctr
          ..emitPositionMs(10200)
          ..emitPositionMs(12500)
          ..emitPositionMs(14900);
        expect(ctr.fakeMuted, isTrue);

        // Leaving segment restores sound cleanly.
        ctr.emitPositionMs(15000);
        expect(ctr.fakeMuted, isFalse);
      },
    );

    test(
      'exiting mute segment clears mpv sponsor mute even when player is manually muted',
      () {
        final ctr = _TestBlockController(_TestBlockConfig())
          ..handleSBData([
            SegmentItemModel(
              category: 'jumpscare',
              actionType: 'mute',
              segment: [10000, 15000],
              uuid: 'm-manual-1',
              videoDuration: 120000,
            ),
          ])
          ..emitPositionMs(10500);
        expect(ctr.fakeMuted, isTrue);

        // User manually mutes player (volume=0) while inside mute segment, then leaves.
        ctr
          ..fakeManualMuted = true
          ..emitPositionMs(15500);
        expect(ctr.fakeMuted, isFalse);
        expect(ctr.muteHistory, [true, false]);
      },
    );

    test(
      'enableSpeedUp accelerates through sponsor segment and restores original speed',
      () async {
        final ctr =
            _TestBlockController(
                _TestBlockConfig(testEnableSpeedUp: true, testSpeedUpRate: 4.0),
              )
              ..fakeSpeed = 1.25
              ..handleSBData([
                SegmentItemModel(
                  category: 'sponsor',
                  actionType: 'skip',
                  segment: [10000, 20000],
                  uuid: 'sp1',
                  videoDuration: 120000,
                ),
              ])
              ..emitPositionMs(10100);
        await Future<void>.delayed(Duration.zero);
        expect(ctr.fakeSpeed, 4.0);
        expect(ctr.seekHistory, isEmpty);

        ctr.emitPositionMs(19960);
        await Future<void>.delayed(Duration.zero);
        expect(ctr.fakeSpeed, 1.25);
      },
    );

    test(
      'async setPlaybackSpeed delay does not falsely cancel speed-up or lock rate',
      () async {
        final speedCompleter = Completer<void>();
        final ctr =
            _TestBlockController(
                _TestBlockConfig(testEnableSpeedUp: true, testSpeedUpRate: 4.0),
              )
              ..fakeSpeed = 1.0
              ..pendingSpeedCompleter = speedCompleter
              ..handleSBData([
                SegmentItemModel(
                  category: 'sponsor',
                  actionType: 'skip',
                  segment: [10000, 20000],
                  uuid: 'sp-async-1',
                  videoDuration: 120000,
                ),
              ])
              ..emitPositionMs(10100)
              // While setPlaybackSpeed(4.0) is still awaiting, fakeSpeed is still 1.0.
              ..emitPositionMs(10200)
              ..emitPositionMs(10300);
        expect(ctr.segmentForTest(0).manualCancelled, isFalse);

        // Now setRate(4.0) finishes.
        speedCompleter.complete();
        ctr.pendingSpeedCompleter = null;
        await Future<void>.delayed(Duration.zero);
        expect(ctr.fakeSpeed, 4.0);

        // Exiting segment restores 1.0.
        ctr.emitPositionMs(19980);
        await Future<void>.delayed(Duration.zero);
        expect(ctr.fakeSpeed, 1.0);
      },
    );

    test(
      'leaving segment while speed-up setRate is in flight still restores original speed',
      () async {
        final speedCompleter = Completer<void>();
        final ctr =
            _TestBlockController(
                _TestBlockConfig(testEnableSpeedUp: true, testSpeedUpRate: 4.0),
              )
              ..fakeSpeed = 1.5
              ..pendingSpeedCompleter = speedCompleter
              ..handleSBData([
                SegmentItemModel(
                  category: 'sponsor',
                  actionType: 'skip',
                  segment: [10000, 20000],
                  uuid: 'sp-cancel-1',
                  videoDuration: 120000,
                ),
              ])
              ..emitPositionMs(10100)
              // User seeks past the segment before setRate(4.0) finishes.
              ..emitPositionMs(25000);

        // Once setRate(4.0) resolves, controller must immediately restore 1.5.
        speedCompleter.complete();
        ctr.pendingSpeedCompleter = null;
        await Future<void>.delayed(Duration.zero);
        await Future<void>.delayed(Duration.zero);
        expect(ctr.fakeSpeed, 1.5);
        expect(ctr.speedHistory, [4.0, 1.5]);
      },
    );

    test(
      'genuine external speed change after speed-up settles respects user choice',
      () async {
        final ctr =
            _TestBlockController(
                _TestBlockConfig(testEnableSpeedUp: true, testSpeedUpRate: 4.0),
              )
              ..fakeSpeed = 1.0
              ..handleSBData([
                SegmentItemModel(
                  category: 'sponsor',
                  actionType: 'skip',
                  segment: [10000, 20000],
                  uuid: 'sp-ext-1',
                  videoDuration: 120000,
                ),
              ])
              ..emitPositionMs(10100);
        await Future<void>.delayed(Duration.zero);
        expect(ctr.fakeSpeed, 4.0);

        // User manually switches playback speed to 2.0x.
        ctr
          ..fakeSpeed = 2.0
          ..emitPositionMs(12000);
        await Future<void>.delayed(Duration.zero);
        expect(ctr.fakeSpeed, 2.0);
        expect(ctr.segmentForTest(0).manualCancelled, isTrue);
      },
    );

    test(
      'unskipSegment seeks back and prevents immediate re-skip until leaving segment',
      () async {
        final ctr = _TestBlockController(_TestBlockConfig())
          ..handleSBData([
            SegmentItemModel(
              category: 'sponsor',
              actionType: 'skip',
              segment: [10000, 20000],
              uuid: 'u1',
              videoDuration: 120000,
            ),
          ])
          ..emitPositionMs(10100);
        expect(ctr.seekHistory, [20000]);

        // Use the internal segment instance stored via handleSBData:
        await ctr.unskipSegment(
          SponsorUndoItem(segment: ctr.segmentForTest(0), unskipMs: 10100),
        );
        expect(ctr.fakePosMs, 10100);

        // Staying inside the segment does not re-skip.
        ctr.emitPositionMs(12000);
        expect(ctr.seekHistory.length, 2);

        // Seeking well before the segment resets manualCancelled, so re-entering skips again.
        ctr
          ..emitPositionMs(5000)
          ..emitPositionMs(10200);
        expect(ctr.seekHistory.last, 20000);
      },
    );

    test(
      'async unskipSegment keeps manualCancelled during in-flight seek and cancels all merged segments',
      () async {
        final ctr = _TestBlockController(_TestBlockConfig())
          ..handleSBData([
            SegmentItemModel(
              category: 'sponsor',
              actionType: 'skip',
              segment: [10000, 20000],
              uuid: 'm-seg-1',
              videoDuration: 120000,
            ),
            SegmentItemModel(
              category: 'sponsor',
              actionType: 'skip',
              segment: [20200, 30000],
              uuid: 'm-seg-2',
              videoDuration: 120000,
            ),
          ])
          ..emitPositionMs(10100);
        await Future<void>.delayed(Duration.zero);
        expect(ctr.seekHistory, [30000]);

        final undoItem = ctr.lastUndoItemForTest!;
        expect(undoItem.segments.length, 2);

        // Start async unskip while position is still at 31s (beyond end + 500ms).
        final unskipCompleter = Completer<void>();
        ctr.pendingSeekCompleter = unskipCompleter;
        final unskipFuture = ctr.unskipSegment(undoItem);

        // Position ticks at 31s while seek back to 10.1s is in flight must NOT reset manualCancelled.
        ctr.emitPositionMs(31000);
        expect(ctr.segmentForTest(0).manualCancelled, isTrue);
        expect(ctr.segmentForTest(1).manualCancelled, isTrue);

        unskipCompleter.complete();
        ctr.pendingSeekCompleter = null;
        await unskipFuture;

        // Even one stale tick at 31.1s before seek settles keeps manualCancelled intact.
        ctr.emitPositionMs(31100);
        expect(ctr.segmentForTest(0).manualCancelled, isTrue);
        expect(ctr.segmentForTest(1).manualCancelled, isTrue);

        // Playing through BOTH previously merged segments must not re-skip either one.
        ctr
          ..emitPositionMs(10100)
          ..emitPositionMs(15000)
          ..emitPositionMs(20500)
          ..emitPositionMs(25000);
        expect(ctr.seekHistory, [30000, 10100]);

        // After exiting past 30.5s, manualCancelled resets cleanly.
        ctr.emitPositionMs(31000);
        expect(ctr.segmentForTest(0).manualCancelled, isFalse);
        expect(ctr.segmentForTest(1).manualCancelled, isFalse);
      },
    );

    test(
      'deferred segmentProgressList builds once timeLength and player become ready',
      () async {
        final ctr = _TestBlockController(_TestBlockConfig())
          ..fakeDurationMs = null
          ..fakePlayerReady = false
          ..handleSBData([
            SegmentItemModel(
              category: 'sponsor',
              actionType: 'skip',
              segment: [10000, 20000],
              uuid: 'deferred-1',
            ),
          ]);

        expect(ctr.segmentProgressList, isEmpty);

        // initSkip while player is not ready is a safe no-op.
        await ctr.initSkip();
        expect(ctr.segmentProgressList, isEmpty);

        // Once video metadata & player are ready, initSkip populates progress bar segments.
        ctr
          ..fakeDurationMs = 100000
          ..fakePlayerReady = true;
        await ctr.initSkip();
        expect(ctr.segmentProgressList.length, 1);
        expect(ctr.segmentProgressList.first.start, closeTo(0.1, 0.001));
        expect(ctr.segmentProgressList.first.end, closeTo(0.2, 0.001));
      },
    );

    test('whitelisted channel disables skipping, muting, and speed-up', () {
      final ctr = _TestBlockController(_TestBlockConfig())
        ..fakeWhitelisted = true
        ..handleSBData([
          SegmentItemModel(
            category: 'sponsor',
            actionType: 'skip',
            segment: [0, 10000],
            uuid: 'w1',
            videoDuration: 120000,
          ),
          SegmentItemModel(
            category: 'jumpscare',
            actionType: 'mute',
            segment: [15000, 20000],
            uuid: 'w2',
            videoDuration: 120000,
          ),
        ]);

      expect(ctr.getFirstSegment(), isNull);
      ctr.emitPositionMs(5000);
      expect(ctr.seekHistory, isEmpty);
      ctr.emitPositionMs(16000);
      expect(ctr.fakeMuted, isFalse);
    });
  });
}
