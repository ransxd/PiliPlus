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
  int fakeDurationMs = 120000;
  int fakePosMs = 0;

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
    fakeSpeed = speed;
    speedHistory.add(speed);
  }

  @override
  Future<void> seekTo(Duration duration) async {
    fakePosMs = duration.inMilliseconds;
    seekHistory.add(fakePosMs);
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

    test('SegmentModel.tryFromItemModel handles mute, unknown category, and blockLimit', () {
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
    });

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
