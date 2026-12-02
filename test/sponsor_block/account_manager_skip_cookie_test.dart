import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:PiliPlus/models/common/sponsor_block/segment_type.dart';
import 'package:PiliPlus/models/common/sponsor_block/skip_type.dart';
import 'package:PiliPlus/utils/accounts/account_manager/account_mgr.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';

class _StubHttpClientAdapter implements HttpClientAdapter {
  _StubHttpClientAdapter(this.handler);

  final ResponseBody Function(RequestOptions options) handler;
  final List<RequestOptions> capturedRequests = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    capturedRequests.add(options);
    return handler(options);
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  late Directory tempDir;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('piliplus-sb-pref-test-');
    Hive.init(tempDir.path);
    GStorage.setting = await Hive.openBox('setting');
  });

  setUp(() async {
    await GStorage.setting.clear();
  });

  tearDownAll(() async {
    await Hive.close();
    await tempDir.delete(recursive: true);
  });

  group('SponsorBlock default preferences', () {
    test(
      'SponsorBlock is enabled by default and auto-skips Sponsor segments',
      () {
        expect(Pref.enableSponsorBlock, isTrue);

        final settings = Pref.blockSettings;
        final sponsorSetting = settings.firstWhere(
          (pair) => pair.first == SegmentType.sponsor,
        );
        expect(sponsorSetting.second, SkipType.alwaysSkip);
      },
    );
  });

  group('AccountManager skipCookie interceptor', () {
    test(
      'handles 200 response with skipCookie: true without TypeError or cookies',
      () async {
        final adapter = _StubHttpClientAdapter(
          (_) => ResponseBody.fromString(
            jsonEncode([
              {
                'videoID': 'BV1bY4y1v7Mb',
                'segments': [
                  {
                    'category': 'sponsor',
                    'actionType': 'skip',
                    'segment': [10.0, 20.0],
                    'UUID': 'seg-1',
                  },
                ],
              },
            ]),
            200,
            headers: {
              Headers.contentTypeHeader: [Headers.jsonContentType],
            },
          ),
        );

        final dio = Dio()
          ..httpClientAdapter = adapter
          ..interceptors.add(AccountManager());

        final res = await dio.get<dynamic>(
          'https://bsbsb.top/api/skipSegments/7520',
          options: Options(
            extra: const {'skipCookie': true},
            validateStatus: (_) => true,
          ),
        );

        expect(res.statusCode, 200);
        expect(res.data, isA<List<dynamic>>());
        expect((res.data as List).first['videoID'], 'BV1bY4y1v7Mb');
        expect(adapter.capturedRequests.length, 1);
        expect(
          adapter.capturedRequests.first.headers[HttpHeaders.cookieHeader],
          isNull,
        );
      },
    );

    test(
      'handles HTTP error response with skipCookie: true without TypeError',
      () async {
        final adapter = _StubHttpClientAdapter(
          (_) => ResponseBody.fromString('Service Unavailable', 503),
        );

        final dio = Dio()
          ..httpClientAdapter = adapter
          ..interceptors.add(AccountManager());

        await expectLater(
          dio.get<dynamic>(
            'https://bsbsb.cc/api/skipSegments/7520',
            options: Options(
              extra: const {'skipCookie': true, 'silentError': true},
            ),
          ),
          throwsA(
            isA<DioException>().having(
              (e) => e.response?.statusCode,
              'statusCode',
              503,
            ),
          ),
        );
      },
    );

    test(
      'handles 404 response with validateStatus: (_) => true cleanly',
      () async {
        final adapter = _StubHttpClientAdapter(
          (_) => ResponseBody.fromString('Not Found', 404),
        );

        final dio = Dio()
          ..httpClientAdapter = adapter
          ..interceptors.add(AccountManager());

        final res = await dio.get<dynamic>(
          'https://bsbsb.top/api/portVideo/7520',
          options: Options(
            extra: const {'skipCookie': true, 'silentError': true},
            validateStatus: (_) => true,
          ),
        );

        expect(res.statusCode, 404);
      },
    );
  });
}
