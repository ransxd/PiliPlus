import 'dart:convert';

import 'package:PiliPlus/build_config.dart';
import 'package:PiliPlus/common/constants.dart';
import 'package:PiliPlus/http/init.dart';
import 'package:PiliPlus/http/loading_state.dart';
import 'package:PiliPlus/http/sponsor_block_api.dart';
import 'package:PiliPlus/http/sponsor_block_router.dart';
import 'package:PiliPlus/models/common/sponsor_block/post_segment_model.dart';
import 'package:PiliPlus/models/common/sponsor_block/segment_type.dart';
import 'package:PiliPlus/models_new/sponsor_block/port_video.dart';
import 'package:PiliPlus/models_new/sponsor_block/segment_item.dart';
import 'package:PiliPlus/models_new/sponsor_block/user_info.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:PiliPlus/utils/utils.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show kDebugMode;

/// https://github.com/hanydd/BilibiliSponsorBlock/wiki/API
abstract final class SponsorBlock {
  static final SponsorBlockServerRouter router = SponsorBlockServerRouter();

  static String get blockServer => Pref.blockServer;

  static List<String> get serverAddresses =>
      SponsorBlockServerRouter.buildServerList(
        primary: Pref.blockServer,
        followOfficialMirrors: Pref.blockFollowOfficialMirrors,
        customMirrors: Pref.blockMirrorServers,
      );

  static bool isSponsorBlockUrl(String url) {
    for (final base in serverAddresses) {
      if (url.startsWith(base)) return true;
    }
    for (final node in SponsorBlockServerRouter.officialNodes) {
      if (url.startsWith(node.address)) return true;
    }
    return false;
  }

  static Options _buildOptions({bool silentError = false}) => Options(
    followRedirects: true,
    // https://github.com/hanydd/BilibiliSponsorBlock/wiki/API#1-%E5%85%AC%E7%94%A8%E5%8F%82%E6%95%B0
    headers: kDebugMode
        ? null
        : {
            'origin': Constants.appName,
            'x-ext-version': BuildConfig.versionName,
          },
    extra: {
      'skipCookie': true,
      if (silentError) 'silentError': true,
    },
    validateStatus: (status) => true,
  );

  static final options = _buildOptions();

  static String videoIdHashPrefix(String bvid) {
    return sha256.convert(utf8.encode(bvid)).toString().substring(0, 4);
  }

  static Error getErrMsg(Response res) {
    String statusMessage = switch (res.statusCode) {
      200 => '意料之外的响应',
      400 => '参数错误',
      403 => '被自动审核机制拒绝',
      404 => '未找到数据',
      409 => '重复提交',
      429 => '提交太快（触发速率控制）',
      500 => '服务器无法获取信息',
      -1 =>
        res.data is Map ? res.data['message'].toString() : res.data.toString(),
      _ => res.statusMessage ?? res.statusCode.toString(),
    };
    if (res.statusCode != null && res.statusCode != -1) {
      final data = res.data;
      if (res.statusCode == 200 ||
          (data is String && data.isNotEmpty && data.length < 200)) {
        statusMessage = '$statusMessage：$data';
      }
    }
    return Error(statusMessage, code: res.statusCode);
  }

  static String _api(String baseUrl, String url) =>
      '${SponsorBlockServerRouter.normalizeAddress(baseUrl)}/api/$url';

  static Future<Response<dynamic>> _requestWithRouter({
    required String method,
    required String endpoint,
    Map<String, dynamic>? queryParameters,
    dynamic data,
    bool retryable = false,
  }) async {
    final candidates = router.selectCandidates(serverAddresses);
    if (candidates.isEmpty) {
      return Response(
        requestOptions: RequestOptions(path: endpoint),
        statusCode: -1,
        data: {'message': '没有可用的空降助手服务器'},
      );
    }

    Response<dynamic>? lastResponse;
    final attempts = retryable ? candidates : [candidates.first];
    for (var i = 0; i < attempts.length; i++) {
      final baseUrl = attempts[i];
      final url = _api(baseUrl, endpoint);
      final reqOptions = _buildOptions(
        silentError: retryable && i < attempts.length - 1,
      );
      final res = method == 'POST'
          ? await Request().post(
              url,
              queryParameters: queryParameters,
              data: data,
              options: reqOptions,
            )
          : await Request().get(
              url,
              queryParameters: queryParameters,
              options: reqOptions,
            );
      lastResponse = res;
      if (!SponsorBlockServerRouter.isRetryableStatus(res.statusCode)) {
        router.recordSuccess(baseUrl);
        return res;
      }
      router.recordFailure(baseUrl);
      if (!retryable) {
        return res;
      }
    }
    return lastResponse!;
  }

  static Future<LoadingState<List<SegmentItemModel>>> getSkipSegments({
    required String bvid,
    required int cid,
  }) async {
    final prefix = videoIdHashPrefix(bvid);
    final res = await _requestWithRouter(
      method: 'GET',
      endpoint: '${SponsorBlockApi.skipSegments}/$prefix',
      retryable: true,
    );

    if (res.statusCode == 200 && res.data is List) {
      final list = res.data as List;
      final cidStr = cid.toString();
      for (final item in list) {
        if (item is Map && item['videoID']?.toString() == bvid) {
          final rawSegments = item['segments'];
          if (rawSegments is List) {
            final segments = rawSegments
                .whereType<Map<String, dynamic>>()
                .where((seg) {
                  final segCid = seg['cid']?.toString();
                  return segCid == null || segCid.isEmpty || segCid == cidStr;
                })
                .map(SegmentItemModel.fromJson)
                .toList();
            if (segments.isNotEmpty) {
              return Success(segments);
            }
          }
          return const Error('未找到数据', code: 404);
        }
      }
      return const Error('未找到数据', code: 404);
    }
    return getErrMsg(res);
  }

  static Future<LoadingState<void>> voteOnSponsorTime({
    required String uuid,
    int? type,
    SegmentType? category,
  }) async {
    assert((type == null) != (category == null));
    final res = await _requestWithRouter(
      method: 'POST',
      endpoint: SponsorBlockApi.voteOnSponsorTime,
      queryParameters: {
        'UUID': uuid,
        'type': ?type,
        'category': ?category?.name,
        'userID': Pref.blockUserID,
      },
    );
    return res.statusCode == 200 ? const Success(null) : getErrMsg(res);
  }

  static Future<LoadingState<void>> viewedVideoSponsorTime(String uuid) async {
    final res = await _requestWithRouter(
      method: 'POST',
      endpoint: SponsorBlockApi.viewedVideoSponsorTime,
      data: {'UUID': uuid},
    );
    return res.statusCode == 200 ? const Success(null) : getErrMsg(res);
  }

  static Future<LoadingState<void>> uptimeStatus() async {
    final res = await _requestWithRouter(
      method: 'GET',
      endpoint: SponsorBlockApi.uptimeStatus,
      retryable: true,
    );
    if (res.statusCode == 200 &&
        res.data is String &&
        Utils.isStringNumeric(res.data)) {
      return const Success(null);
    }
    return getErrMsg(res);
  }

  static Future<bool> probeServer(String baseUrl) async {
    final normalized = SponsorBlockServerRouter.normalizeAddress(baseUrl);
    if (normalized.isEmpty) return false;
    final res = await Request().get(
      _api(normalized, SponsorBlockApi.ready),
      options: _buildOptions(silentError: true),
    );
    final ok = res.statusCode == 200;
    if (ok) {
      router.recordSuccess(normalized);
    } else {
      router.recordFailure(normalized);
    }
    return ok;
  }

  static Future<LoadingState<UserInfo>> userInfo(
    List<String> query, {
    String? userId,
  }) async {
    final res = await _requestWithRouter(
      method: 'GET',
      endpoint: SponsorBlockApi.userInfo,
      queryParameters: {
        'userID': userId ?? Pref.blockUserID,
        'values': jsonEncode(query),
      },
      retryable: true,
    );
    if (res.statusCode == 200 && res.data is Map<String, dynamic>) {
      return Success(UserInfo.fromJson(res.data));
    }
    return getErrMsg(res);
  }

  static Future<LoadingState<List<SegmentItemModel>>> postSkipSegments({
    required String bvid,
    required int cid,
    required double videoDuration,
    required List<PostSegmentModel> segments,
  }) async {
    final res = await _requestWithRouter(
      method: 'POST',
      endpoint: SponsorBlockApi.skipSegments,
      data: {
        'videoID': bvid,
        'cid': cid.toString(),
        'userID': Pref.blockUserID,
        'userAgent': kDebugMode
            ? Constants.userAgent
            : '${Constants.appName}/${BuildConfig.versionName}',
        'videoDuration': videoDuration,
        'segments': segments
            .map(
              (item) => {
                'segment': [item.segment.first, item.segment.second],
                'category': item.category.name,
                'actionType': item.actionType.name,
              },
            )
            .toList(),
      },
    );

    if (res.statusCode == 200) {
      if (res.data case final List list) {
        return Success(list.map((i) => SegmentItemModel.fromJson(i)).toList());
      }
    }
    return getErrMsg(res);
  }

  /// {
  ///   "bvID": string,     // B站视频BVID
  ///   "cid": string,      // 视频CID
  ///   "ytbID": string,    // YouTube视频ID
  ///   "UUID": string,     // 绑定记录的UUID（不是视频中片段的UUID，是绑定记录本身的UUID）
  ///   "votes": int,       // 绑定记录的投票数
  ///   "locked": int|bool, // 绑定记录是否锁定
  /// }
  static Future<LoadingState<PortVideoModel>> getPortVideo({
    required String bvid,
    required int cid,
  }) async {
    final prefix = videoIdHashPrefix(bvid);
    final res = await _requestWithRouter(
      method: 'GET',
      endpoint: '${SponsorBlockApi.portVideo}/$prefix',
      retryable: true,
    );

    if (res.statusCode == 200) {
      final cidStr = cid.toString();
      if (res.data case final List list) {
        for (final item in list) {
          if (item is Map<String, dynamic>) {
            final model = PortVideoModel.fromJson(item);
            if (model.bvid == bvid &&
                (model.cid.isEmpty || model.cid == cidStr)) {
              return Success(model);
            }
          }
        }
        return const Error('未找到数据', code: 404);
      } else if (res.data case final Map<String, dynamic> data) {
        final model = PortVideoModel.fromJson(data);
        if (model.ytbId.isNotEmpty) {
          return Success(model);
        }
      }
    }
    return getErrMsg(res);
  }

  static Future<LoadingState<PortVideoModel>> postPortVideo({
    required String bvid,
    required int cid,
    required String ytbId,
    required int videoDuration,
  }) async {
    final res = await _requestWithRouter(
      method: 'POST',
      endpoint: SponsorBlockApi.portVideo,
      data: {
        'bvID': bvid,
        'cid': cid.toString(),
        'ytbID': ytbId,
        'userID': Pref.blockUserID,
        'biliDuration': videoDuration,
        'userAgent': kDebugMode
            ? Constants.userAgent
            : '${Constants.appName}/${BuildConfig.versionName}',
      },
    );

    if (res.statusCode == 200) {
      if (res.data case final Map<String, dynamic> data) {
        final model = PortVideoModel.fromJson(data);
        if (model.uuid.isNotEmpty || model.ytbId.isNotEmpty) {
          return Success(model);
        }
      }
    }
    return getErrMsg(res);
  }

  static Future<LoadingState<void>> votePortVideo({
    required String uuid,
    required String bvid,
    required int type,
  }) async {
    final res = await _requestWithRouter(
      method: 'POST',
      endpoint: SponsorBlockApi.votePort,
      data: {
        'UUID': uuid,
        'bvID': bvid,
        'userID': Pref.blockUserID,
        'type': type,
      },
    );
    return res.statusCode == 200 ? const Success(null) : getErrMsg(res);
  }

  static Future<LoadingState<void>> updatePortedSegments({
    required String bvid,
    required int cid,
    required String uuid,
  }) async {
    final res = await _requestWithRouter(
      method: 'POST',
      endpoint: SponsorBlockApi.updatePortedSegments,
      data: {
        'videoID': bvid,
        'UUID': uuid,
        'cid': cid.toString(),
      },
    );
    return res.statusCode == 200 ? const Success(null) : getErrMsg(res);
  }
}
