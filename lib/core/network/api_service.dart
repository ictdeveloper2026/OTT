import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:logger/logger.dart';
import '../constants/app_constants.dart';
import '../../data/models/content.dart';

/// The single canonical API client (Path B). Returns already-unwrapped JSON data (the `data` field
/// of the backend ApiResponse envelope) so repositories stay thin. Ids are GUID strings. Auth +
/// refresh + retry are handled by interceptors; the JWT lives in flutter_secure_storage.
class ApiService {
  static ApiService? _instance;
  late final Dio _dio;
  final FlutterSecureStorage _storage;
  final Logger _logger;

  ApiService._(this._storage, this._logger) {
    _dio = Dio(BaseOptions(
      baseUrl: AppConstants.apiBaseUrl,
      connectTimeout: const Duration(seconds: 30),
      receiveTimeout: const Duration(seconds: 60),
      sendTimeout: const Duration(seconds: 60),
      headers: {
        'Content-Type': 'application/json',
        'Accept': 'application/json',
        'X-App-Version': AppConstants.appVersion,
        'X-Platform': AppConstants.platform,
        'X-Device-Type': AppConstants.deviceType,
      },
    ));
    _dio.interceptors.addAll([
      _AuthInterceptor(_storage, _dio),
      _LoggingInterceptor(_logger),
      _RetryInterceptor(_dio),
    ]);
  }

  static ApiService get instance => _instance!;
  static void initialize(FlutterSecureStorage storage, Logger logger) {
    _instance ??= ApiService._(storage, logger);
  }

  factory ApiService(FlutterSecureStorage storage, Logger logger) {
    initialize(storage, logger);
    return _instance!;
  }

  Dio get dio => _dio;

  // Unwraps the {success, message, data} envelope; falls back to the raw body.
  dynamic _data(Response r) {
    final body = r.data;
    if (body is Map && body.containsKey('data')) return body['data'];
    return body;
  }

  Map<String, dynamic> _map(Response r) {
    final d = _data(r);
    return d is Map ? Map<String, dynamic>.from(d) : <String, dynamic>{};
  }

  List<dynamic> _list(Response r) {
    final d = _data(r);
    return d is List ? d : const [];
  }

  // Normalizes a backend PagedResultDto ({items,totalCount,page,pageSize}) to the
  // {data,total,hasNextPage} shape the repositories consume.
  Map<String, dynamic> _paged(Response r) {
    final d = _map(r);
    final items = d['items'] ?? d['data'] ?? const [];
    final total = (d['totalCount'] ?? d['total'] ?? (items as List).length) as int;
    final page = (d['page'] ?? 1) as int;
    final pageSize = (d['pageSize'] ?? (items as List).length) as int;
    return {'data': items, 'total': total, 'hasNextPage': page * pageSize < total};
  }

  // ── Auth ──
  Future<Map<String, dynamic>> login({required String email, required String password}) async =>
      _map(await _dio.post('/auth/login', data: {'email': email, 'password': password}));

  Future<Map<String, dynamic>> register({required String name, required String email, required String password, String? phone}) async {
    final parts = name.trim().split(' ');
    return _map(await _dio.post('/auth/register', data: {
      'email': email, 'password': password,
      'firstName': parts.first,
      'lastName': parts.length > 1 ? parts.sublist(1).join(' ') : '',
      'phone': phone,
    }));
  }

  Future<Map<String, dynamic>> socialLogin({required String provider, required String token}) async =>
      _map(await _dio.post('/auth/social', data: {'provider': provider, 'token': token}));

  Future<Map<String, dynamic>> verifyOtp({required String email, required String otp}) async =>
      _map(await _dio.post('/auth/verify-otp', data: {'email': email, 'otp': otp}));

  Future<void> forgotPassword({required String email}) =>
      _dio.post('/auth/forgot-password', data: {'email': email});

  Future<void> resetPassword({required String token, required String password}) =>
      _dio.post('/auth/reset-password', data: {'token': token, 'newPassword': password});

  Future<void> logout() => _dio.post('/auth/logout');

  // Persists the JWT so the auth interceptor can attach it; matches the keys it reads.
  Future<void> saveSession(Map<String, dynamic> data) async {
    final access = data['accessToken'] as String?;
    final refresh = data['refreshToken'] as String?;
    if (access != null) await _storage.write(key: 'access_token', value: access);
    if (refresh != null) await _storage.write(key: 'refresh_token', value: refresh);
  }
  Future<void> clearSession() => _storage.deleteAll();

  // No backend /me endpoint; reconstruct the current user from the stored JWT claims so a saved
  // session auto-restores on launch. Returns null when there's no (valid) token → show login.
  Future<Map<String, dynamic>?> getMe() async {
    final token = await _storage.read(key: 'access_token');
    if (token == null) return null;
    try {
      final parts = token.split('.');
      if (parts.length != 3) return null;
      final payload = jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(parts[1])))) as Map<String, dynamic>;
      const idClaim = 'http://schemas.xmlsoap.org/ws/2005/05/identity/claims/nameidentifier';
      const emailClaim = 'http://schemas.xmlsoap.org/ws/2005/05/identity/claims/emailaddress';
      final id = (payload[idClaim] ?? payload['nameid'] ?? payload['sub'] ?? '').toString();
      if (id.isEmpty) return null;
      return {
        'id': id,
        'name': (payload['full_name'] ?? payload['name'] ?? '').toString(),
        'email': (payload[emailClaim] ?? payload['email'] ?? '').toString(),
      };
    } catch (_) {
      return null;
    }
  }

  // Reads the role claim from the stored JWT so the UI can show admin-only actions.
  // The backend still enforces authorization server-side; this is purely for UX.
  Future<bool> isAdmin() async {
    final token = await _storage.read(key: 'access_token');
    if (token == null) return false;
    try {
      final parts = token.split('.');
      if (parts.length != 3) return false;
      final payload = jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(parts[1])))) as Map<String, dynamic>;
      const roleClaim = 'http://schemas.microsoft.com/ws/2008/06/identity/claims/role';
      final role = payload[roleClaim] ?? payload['role'];
      if (role is List) return role.map((e) => e.toString().toLowerCase()).contains('admin');
      return role?.toString().toLowerCase() == 'admin';
    } catch (_) {
      return false;
    }
  }

  // ── Branding / Config ──
  Future<Response> getPublicConfig() => _dio.get('/config/public');

  Future<BrandingConfig> getBrandingConfig() async {
    final res = await getPublicConfig();
    final data = _map(res);
    final branding = (data['branding'] is Map) ? Map<String, dynamic>.from(data['branding']) : data;
    return BrandingConfig.fromJson(branding);
  }

  Future<void> updateBrandingConfig(BrandingConfig branding) =>
      _dio.put('/admin/branding', data: branding.toJson());

  Future<Map<String, dynamic>> getAppBootstrap() async => _map(await getPublicConfig());

  // ── Profiles ──
  Future<List<dynamic>> getProfiles() async => _list(await _dio.get('/profiles'));

  Future<Map<String, dynamic>> createProfile({required String name, String? avatarUrl, bool isKid = false}) async =>
      _map(await _dio.post('/profiles', data: {'name': name, 'avatarUrl': avatarUrl, 'isKids': isKid}));

  Future<Map<String, dynamic>> updateProfile({required String profileId, String? name, String? avatarUrl}) async =>
      _map(await _dio.put('/profiles/$profileId', data: {'name': name, 'avatarUrl': avatarUrl}));

  Future<void> deleteProfile(String profileId) => _dio.delete('/profiles/$profileId');

  // Backend route is POST /auth/select-profile {profileId}; it returns a NEW access token with the
  // profile_id claim, which we MUST persist or every profile-scoped call fails "no active profile".
  Future<Map<String, dynamic>> selectProfile(String profileId) async {
    final data = _map(await _dio.post('/auth/select-profile', data: {'profileId': profileId}));
    await saveSession(data);
    return data;
  }

  Future<void> setProfilePin({required String profileId, required String pin}) =>
      _dio.put('/profiles/$profileId', data: {'pin': pin});

  Future<Map<String, dynamic>> verifyProfilePin({required String profileId, required String pin}) async =>
      _map(await _dio.post('/profiles/$profileId/verify-pin', data: {'pin': pin}));

  // ── Catalog ──
  Future<List<dynamic>> getBanners() async => (_map(await _dio.get('/contents/home'))['banners'] as List?) ?? const [];
  Future<List<dynamic>> getContentRows() async => (_map(await _dio.get('/contents/home'))['rows'] as List?) ?? const [];
  Future<List<dynamic>> getFeatured() async => _list(await _dio.get('/contents/featured'));
  Future<Map<String, dynamic>> getContent(String contentId) async => _map(await _dio.get('/contents/$contentId'));
  Future<List<dynamic>> getRelated(String contentId) async => _list(await _dio.get('/contents/$contentId/related'));

  Future<Map<String, dynamic>> search({required String query, String? genre, String? type, int page = 1}) async =>
      _paged(await _dio.get('/contents/search', queryParameters: {
        'q': query, if (type != null) 'type': type, if (genre != null) 'genre': genre, 'page': page,
      }));

  Future<Map<String, dynamic>> getByGenre(String genreId, {int page = 1}) async =>
      _paged(await _dio.get('/contents/genre/$genreId', queryParameters: {'page': page}));

  // Backend returns {stream: StreamUrlsDto, streamSessionId, ...}; normalize the nested
  // StreamUrlsDto (hls/streamProvider/youtubeId/…) into the flat shape StreamInfo.fromJson reads.
  Future<Map<String, dynamic>> getStreamUrl({required String contentId, String? episodeId}) async {
    final data = _map(await _dio.get('/contents/$contentId/stream',
        queryParameters: {if (episodeId != null) 'episodeId': episodeId}));
    final s = data['stream'] is Map ? Map<String, dynamic>.from(data['stream']) : data;
    return {
      'url': s['hls'] ?? s['youtubeUrl'] ?? s['vimeoUrl'] ?? '',
      'type': s['streamProvider'] ?? 'hls',
      'youtubeVideoId': s['youtubeId'],
      'vimeoVideoId': s['vimeoId'],
      'isDrm': s['drmLicenseUrl'] != null,
      'drmLicenseUrl': s['drmLicenseUrl'],
      'qualities': s['qualities'] is Map
          ? (s['qualities'] as Map).entries.map((e) => {'quality': e.key, 'url': e.value}).toList()
          : (s['qualities'] ?? const []),
      'subtitles': s['subtitles'] ?? const [],
      'audioTracks': s['audioTracks'] ?? const [],
      'streamSessionId': data['streamSessionId'],
    };
  }

  // ── Watch history / list / ratings ──
  Future<List<dynamic>> getContinueWatching() async => _list(await _dio.get('/watch-history/continue'));
  Future<List<dynamic>> getWatchlist() async => _list(await _dio.get('/watchlist'));
  Future<void> addToWatchlist(String contentId) => _dio.post('/watchlist', data: {'contentId': contentId});
  Future<void> removeFromWatchlist(String contentId) => _dio.delete('/watchlist/$contentId');
  Future<void> rateContent(String contentId, double rating) =>
      _dio.post('/contents/$contentId/rate', data: {'rating': rating});

  Future<void> updateWatchHistory({
    required String contentId, String? episodeId, required int positionSeconds, required int durationSeconds,
  }) =>
      _dio.post('/watch-history/$contentId/progress', data: {
        'watchedSeconds': positionSeconds, 'totalSeconds': durationSeconds, 'episodeId': episodeId,
      });

  /// Fire-and-forget granular playback telemetry (play/pause/seek/resume/complete) for first-party
  /// analytics. Best-effort: callers swallow failures so telemetry never disrupts playback.
  Future<void> recordPlaybackEvent({
    required String contentId, required String type, required int positionSeconds, int? seekToSeconds, String? episodeId,
  }) =>
      _dio.post('/contents/$contentId/events', data: {
        'type': type, 'positionSeconds': positionSeconds, 'seekToSeconds': seekToSeconds, 'episodeId': episodeId,
      });

  /// Fire-and-forget Quality-of-Experience telemetry: startup time / rebuffer stall (valueMs) or a
  /// playback_error. Feeds the studio QoE dashboard. Best-effort — never disrupts playback.
  Future<void> recordQoeEvent({
    required String contentId, required String type, required int valueMs, required int positionSeconds, String? episodeId,
  }) =>
      _dio.post('/contents/$contentId/qoe', data: {
        'type': type, 'valueMs': valueMs, 'positionSeconds': positionSeconds, 'episodeId': episodeId,
      });

  // ── Live ──
  Future<List<dynamic>> getLiveStreams() async => (_map(await _dio.get('/live'))['items'] as List?) ?? const [];
  Future<Map<String, dynamic>> getLiveStream(String streamId) async => _map(await _dio.get('/live/$streamId'));

  // ── Live TV (IPTV channels, backend LiveTvController) ──
  Future<Map<String, dynamic>> getLiveTvChannels({
    String? country, String? language, String? category, String? q, int page = 1, int pageSize = 40,
  }) async =>
      _map(await _dio.get('/livetv/channels', queryParameters: {
        if (country != null && country.isNotEmpty) 'country': country,
        if (language != null && language.isNotEmpty) 'language': language,
        if (category != null && category.isNotEmpty) 'category': category,
        if (q != null && q.isNotEmpty) 'q': q,
        'page': page, 'pageSize': pageSize,
      }));

  Future<Map<String, dynamic>> getLiveTvFilters() async => _map(await _dio.get('/livetv/filters'));

  // Admin-only: kicks off the iptv-org sync (backend enqueues a Hangfire job).
  Future<String> adminSyncLiveTv() async {
    final r = await _dio.post('/admin/livetv/sync');
    final body = r.data;
    return (body is Map && body['message'] != null) ? body['message'].toString() : 'Channel sync started.';
  }

  // ── Subscriptions / billing ──
  Future<List<dynamic>> getSubscriptionPlans() async => _list(await _dio.get('/plans'));
  Future<Map<String, dynamic>?> getMySubscription() async {
    final r = await _dio.get('/subscriptions/me');
    final d = _data(r);
    return d is Map ? Map<String, dynamic>.from(d) : null;
  }

  Future<Map<String, dynamic>> initiateSubscription({required String planId, String? promoCode}) async =>
      _map(await _dio.post('/subscriptions/initiate', data: {'planId': planId, 'promoCode': promoCode}));

  Future<Map<String, dynamic>> confirmSubscription({required String orderId, required String paymentId, String? signature}) async =>
      _map(await _dio.post('/subscriptions/confirm', data: {'orderId': orderId, 'paymentId': paymentId, 'signature': signature}));

  Future<void> cancelSubscription() => _dio.post('/subscriptions/cancel', data: {'reason': 'user_requested'});

  Future<Map<String, dynamic>> validatePromo({required String code, required String planId}) async =>
      _map(await _dio.post('/promo/validate', data: {'code': code, 'planId': planId}));

  // Backend splits IAP by store: /subscriptions/iap/google ({productId, purchaseToken}) and
  // /subscriptions/iap/apple ({receiptData}).
  Future<Map<String, dynamic>> verifyIap({required String productId, required String purchaseToken, required String platform}) async =>
      platform.toLowerCase() == 'apple' || platform.toLowerCase() == 'ios'
          ? _map(await _dio.post('/subscriptions/iap/apple', data: {'receiptData': purchaseToken}))
          : _map(await _dio.post('/subscriptions/iap/google', data: {'productId': productId, 'purchaseToken': purchaseToken}));

  Future<List<dynamic>> getInvoices() async => _list(await _dio.get('/invoices'));
  Future<Map<String, dynamic>> getParentalControl() async => _map(await _dio.get('/profiles/parental-control'));
  Future<void> saveParentalControl(Map<String, dynamic> data) => _dio.put('/profiles/parental-control', data: data);

  // ── Admin ──
  Future<Map<String, dynamic>> getAdminStats() async => _map(await _dio.get('/admin/stats'));
  Future<List<dynamic>> getAdminAnalytics({String period = '30d'}) async => _list(await _dio.get('/admin/revenue', queryParameters: {'period': period}));
  Future<List<dynamic>> adminGetTopContent({int limit = 10}) async =>
      _list(await _dio.get('/admin/analytics/top-content', queryParameters: {'limit': limit}));
  Future<List<dynamic>> adminGetRegions() async => _list(await _dio.get('/admin/analytics/regions'));
  // First-party viewer-behaviour reports.
  Future<Map<String, dynamic>> adminGetTimeOfDay({String period = '30d'}) async =>
      _map(await _dio.get('/admin/analytics/time-of-day', queryParameters: {'period': period}));
  Future<List<dynamic>> adminGetGenreConsumption({String period = '30d'}) async =>
      _list(await _dio.get('/admin/analytics/genres', queryParameters: {'period': period}));
  Future<List<dynamic>> adminGetDeviceBreakdown({String period = '30d'}) async =>
      _list(await _dio.get('/admin/analytics/devices', queryParameters: {'period': period}));
  Future<Map<String, dynamic>> adminGetEngagement(String contentId, {int bucketSeconds = 30, String period = '90d'}) async =>
      _map(await _dio.get('/admin/analytics/engagement/$contentId',
          queryParameters: {'bucketSeconds': bucketSeconds, 'period': period}));
  Future<Map<String, dynamic>> adminGetQoe({String period = '30d'}) async =>
      _map(await _dio.get('/admin/analytics/qoe', queryParameters: {'period': period}));
  Future<List<dynamic>> adminGetPlans() async => _list(await _dio.get('/admin/plans'));
  Future<void> adminCreatePlan(Map<String, dynamic> data) => _dio.post('/admin/plans', data: data);
  Future<void> adminUpdatePlan(String id, Map<String, dynamic> data) => _dio.put('/admin/plans/$id', data: data);
  Future<List<dynamic>> adminGetPromos() async => _list(await _dio.get('/admin/promos'));
  Future<void> adminCreatePromo(Map<String, dynamic> data) => _dio.post('/admin/promos', data: data);
  Future<List<dynamic>> adminGetContentRows() async => _list(await _dio.get('/admin/content-rows'));
  Future<void> adminCreateContentRow(Map<String, dynamic> data) => _dio.post('/admin/content-rows', data: data);
  Future<Map<String, dynamic>> adminGetContents({int page = 1, String? search}) async =>
      _paged(await _dio.get('/admin/contents', queryParameters: {'page': page, if (search != null) 'q': search}));
  Future<void> adminDeleteContent(String contentId) => _dio.delete('/admin/contents/$contentId');
  Future<void> adminToggleContent(String contentId, bool isActive) =>
      _dio.put('/admin/contents/$contentId', data: {'status': isActive ? 'published' : 'draft'});
  Future<Map<String, dynamic>> adminGetUsers({int page = 1, String? search, String? role}) async =>
      _paged(await _dio.get('/admin/users', queryParameters: {
        'page': page,
        if (search != null && search.isNotEmpty) 'q': search,
        if (role != null && role != 'all') 'role': role,
      }));
  Future<void> adminChangeUserStatus(String userId, String status) =>
      _dio.put('/admin/users/$userId/status', data: {'status': status});
  Future<List<dynamic>> adminGetLiveStreams() async => (_map(await _dio.get('/admin/live'))['items'] as List?) ?? const [];
  Future<List<dynamic>> adminGetSubscriptionPlans() async => _list(await _dio.get('/plans'));
  Future<Map<String, dynamic>> adminGetContent(String id) async => _map(await _dio.get('/admin/contents/$id'));
  Future<String> adminUploadContentImage(String contentId, FormData form) async =>
      (_map(await _dio.post('/admin/contents/$contentId/image', data: form))['url'] ?? '').toString();
  Future<List<dynamic>> adminGetGenres() async => _list(await _dio.get('/admin/genres'));
  Future<Map<String, dynamic>> adminCreateContent(Map<String, dynamic> data) async => _map(await _dio.post('/admin/contents', data: data));
  Future<Map<String, dynamic>> adminUpdateContent(String id, Map<String, dynamic> data) async => _map(await _dio.put('/admin/contents/$id', data: data));
  Future<void> adminUploadVideo(String contentId, String playerType, String? videoId, {FormData? formData}) =>
      formData != null
          ? _dio.post('/admin/contents/$contentId/video', data: formData)
          : _dio.post('/admin/contents/$contentId/video', data: {'playerType': playerType, 'videoId': videoId});

  // ── Subtitle & audio track management (per title) ──
  Future<Map<String, dynamic>> adminGetTracks(String contentId) async =>
      _map(await _dio.get('/admin/contents/$contentId/tracks'));
  Future<void> adminAddSubtitle(String contentId, FormData form) =>
      _dio.post('/admin/contents/$contentId/subtitles', data: form);
  Future<void> adminDeleteSubtitle(String contentId, String subtitleId) =>
      _dio.delete('/admin/contents/$contentId/subtitles/$subtitleId');
  Future<void> adminAddAudioTrack(String contentId, Map<String, dynamic> data) =>
      _dio.post('/admin/contents/$contentId/audio-tracks', data: data);
  Future<void> adminDeleteAudioTrack(String contentId, String trackId) =>
      _dio.delete('/admin/contents/$contentId/audio-tracks/$trackId');

  // ── Community: suggestions & polls (user) ──
  Future<List<dynamic>> getSuggestions({String sort = 'top', String? status, int page = 1}) async =>
      _list(await _dio.get('/suggestions', queryParameters: {
        'sort': sort, if (status != null) 'status': status, 'page': page,
      }));
  Future<Map<String, dynamic>> createSuggestion(String title, String? description) async =>
      _map(await _dio.post('/suggestions', data: {'title': title, if (description != null && description.isNotEmpty) 'description': description}));
  Future<Map<String, dynamic>> toggleSuggestionUpvote(String id) async =>
      _map(await _dio.post('/suggestions/$id/upvote'));
  Future<List<dynamic>> getPolls({String status = 'active'}) async =>
      _list(await _dio.get('/polls', queryParameters: {'status': status}));
  Future<Map<String, dynamic>> getPoll(String id) async => _map(await _dio.get('/polls/$id'));
  Future<Map<String, dynamic>> votePoll(String pollId, String optionId) async =>
      _map(await _dio.post('/polls/$pollId/vote', data: {'optionId': optionId}));

  // ── Community (admin) ──
  Future<List<dynamic>> adminGetSuggestions({String? status}) async =>
      _list(await _dio.get('/admin/suggestions', queryParameters: {if (status != null) 'status': status}));
  Future<void> adminUpdateSuggestionStatus(String id, String status, {String? linkedContentId}) =>
      _dio.put('/admin/suggestions/$id/status', data: {'status': status, if (linkedContentId != null) 'linkedContentId': linkedContentId});
  Future<void> adminDeleteSuggestion(String id) => _dio.delete('/admin/suggestions/$id');
  Future<Map<String, dynamic>> adminPromoteSuggestion(String id, {String? question, List<String>? options, String? endsAt}) async =>
      _map(await _dio.post('/admin/suggestions/$id/promote', data: {
        if (question != null) 'question': question,
        'options': options ?? const [],
        if (endsAt != null) 'endsAt': endsAt,
      }));
  Future<Map<String, dynamic>> adminCreatePoll({required String question, String? description, required List<String> options, String? endsAt}) async =>
      _map(await _dio.post('/admin/polls', data: {
        'question': question,
        if (description != null && description.isNotEmpty) 'description': description,
        'options': options,
        if (endsAt != null) 'endsAt': endsAt,
      }));
  Future<void> adminUpdatePoll(String id, {String? question, String? description, String? status, String? endsAt}) =>
      _dio.put('/admin/polls/$id', data: {
        if (question != null) 'question': question,
        if (description != null) 'description': description,
        if (status != null) 'status': status,
        if (endsAt != null) 'endsAt': endsAt,
      });
  Future<void> adminDeletePoll(String id) => _dio.delete('/admin/polls/$id');
}

class _AuthInterceptor extends Interceptor {
  final FlutterSecureStorage _storage;
  final Dio _dio;
  bool _isRefreshing = false;
  final List<RequestOptions> _pendingRequests = [];

  _AuthInterceptor(this._storage, this._dio);

  @override
  Future<void> onRequest(RequestOptions options, RequestInterceptorHandler handler) async {
    final token = await _storage.read(key: 'access_token');
    if (token != null) options.headers['Authorization'] = 'Bearer $token';
    handler.next(options);
  }

  @override
  Future<void> onError(DioException err, ErrorInterceptorHandler handler) async {
    if (err.response?.statusCode == 401 && !err.requestOptions.path.contains('/auth/')) {
      if (_isRefreshing) {
        _pendingRequests.add(err.requestOptions);
        return;
      }
      _isRefreshing = true;
      try {
        final refreshToken = await _storage.read(key: 'refresh_token');
        if (refreshToken == null) { handler.next(err); return; }
        final res = await _dio.post('/auth/refresh', data: {'refreshToken': refreshToken});
        final newToken = res.data['accessToken'] ?? (res.data['data']?['accessToken']);
        await _storage.write(key: 'access_token', value: newToken);
        for (final pending in _pendingRequests) {
          pending.headers['Authorization'] = 'Bearer $newToken';
          await _dio.fetch(pending);
        }
        _pendingRequests.clear();
        err.requestOptions.headers['Authorization'] = 'Bearer $newToken';
        handler.resolve(await _dio.fetch(err.requestOptions));
      } catch (e) {
        await _storage.deleteAll();
        handler.next(err);
      } finally {
        _isRefreshing = false;
      }
    } else {
      handler.next(err);
    }
  }
}

class _LoggingInterceptor extends Interceptor {
  final Logger _logger;
  _LoggingInterceptor(this._logger);

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    _logger.d('→ ${options.method} ${options.path}');
    handler.next(options);
  }

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) {
    _logger.e('✕ ${err.requestOptions.path}: ${err.response?.statusCode} ${err.message}');
    handler.next(err);
  }
}

class _RetryInterceptor extends Interceptor {
  final Dio _dio;
  _RetryInterceptor(this._dio);

  @override
  Future<void> onError(DioException err, ErrorInterceptorHandler handler) async {
    final retryCount = err.requestOptions.extra['retryCount'] ?? 0;
    if (retryCount < 2 && err.type == DioExceptionType.connectionError) {
      err.requestOptions.extra['retryCount'] = retryCount + 1;
      await Future.delayed(Duration(seconds: retryCount + 1));
      try {
        handler.resolve(await _dio.fetch(err.requestOptions));
        return;
      } catch (_) {}
    }
    handler.next(err);
  }
}
