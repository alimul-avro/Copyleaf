import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import 'remote.dart';

// The app's own identity at each service. Whoever builds Copyleaf fills these in once: see
// docs/cloud-sync.md. None of them is a secret in an installed app.
const googleClientId = String.fromEnvironment('GOOGLE_CLIENT_ID');
const googleClientSecret = String.fromEnvironment('GOOGLE_CLIENT_SECRET');
const dropboxAppKey = String.fromEnvironment('DROPBOX_APP_KEY');
const microsoftClientId = String.fromEnvironment('MICROSOFT_CLIENT_ID');

/// How to talk to one service about sign-ins.
class OAuthService {
  const OAuthService(this.name, this.tokenUrl, this.client, {this.deviceUrl, this.scope});
  final String name, tokenUrl;
  final Map<String, String> client;
  final String? deviceUrl, scope;

  static const google = OAuthService('Google Drive', 'https://oauth2.googleapis.com/token',
      {'client_id': googleClientId, 'client_secret': googleClientSecret},
      deviceUrl: 'https://oauth2.googleapis.com/device/code', scope: 'https://www.googleapis.com/auth/drive.appdata');
  static const microsoft = OAuthService(
      'OneDrive', 'https://login.microsoftonline.com/consumers/oauth2/v2.0/token', {'client_id': microsoftClientId},
      deviceUrl: 'https://login.microsoftonline.com/consumers/oauth2/v2.0/devicecode',
      scope: 'Files.ReadWrite.AppFolder offline_access');
  static const dropbox =
      OAuthService('Dropbox', 'https://api.dropboxapi.com/oauth2/token', {'client_id': dropboxAppKey});

  bool get available => client['client_id']!.isNotEmpty;
}

Map<String, dynamic> _json(http.Response r) {
  try {
    return jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
  } on FormatException {
    return {};
  }
}

class DeviceCode {
  DeviceCode(this.userCode, this.url, this._deviceCode, this._interval, this._expires);

  /// The person types this code at [url], on any device.
  final String userCode;
  final Uri url;
  final String _deviceCode;
  final Duration _interval;
  final DateTime _expires;
}

/// Signs in with a code that Copyleaf shows. This works the same way on Windows and Android.
class DeviceSignIn {
  DeviceSignIn(this.service, {http.Client? client}) : _http = client ?? http.Client();
  final OAuthService service;
  final http.Client _http;
  bool _cancelled = false;
  void cancel() => _cancelled = true;

  Future<DeviceCode> start() async {
    final http.Response r;
    try {
      r = await _http.post(Uri.parse(service.deviceUrl!),
          body: {'client_id': service.client['client_id']!, 'scope': service.scope!});
    } on Exception {
      throw SyncError("Can't reach ${service.name}. Check the internet connection.");
    }
    if (r.statusCode != 200) throw SyncError("${service.name} sign-in isn't available now (${r.statusCode}).");
    final j = _json(r);
    return DeviceCode(
        j['user_code'] as String,
        Uri.parse((j['verification_url'] ?? j['verification_uri']) as String),
        j['device_code'] as String,
        Duration(seconds: j['interval'] as int? ?? 5),
        DateTime.now().add(Duration(seconds: j['expires_in'] as int)));
  }

  /// Waits for the person to approve. Returns the refresh token, or null after [cancel].
  Future<String?> finish(DeviceCode code) async {
    var wait = code._interval;
    while (DateTime.now().isBefore(code._expires)) {
      await Future<void>.delayed(wait);
      if (_cancelled) return null;
      final http.Response r;
      try {
        r = await _http.post(Uri.parse(service.tokenUrl), body: {
          ...service.client,
          'device_code': code._deviceCode,
          'grant_type': 'urn:ietf:params:oauth:grant-type:device_code',
        });
      } on Exception {
        continue; // The phone often drops its connection while the browser is in front.
      }
      final j = _json(r);
      if (r.statusCode == 200) return j['refresh_token'] as String;
      switch (j['error']) {
        case 'authorization_pending':
          break;
        case 'slow_down':
          wait += const Duration(seconds: 5);
        case 'access_denied' || 'authorization_declined':
          throw SyncError('${service.name} access was declined.');
        case null when r.statusCode >= 500:
          break;
        default:
          throw SyncError('${service.name} sign-in failed (${j['error']}).');
      }
    }
    throw SyncError('The sign-in code expired. Try again.');
  }
}

/// Signs in to Dropbox, which shows a code that the person brings back to Copyleaf.
class DropboxSignIn {
  DropboxSignIn({http.Client? client}) : _http = client ?? http.Client();
  final http.Client _http;
  final String _verifier = () {
    final r = Random.secure();
    return base64Url.encode(List.generate(48, (_) => r.nextInt(256)));
  }();

  late final Uri url = Uri.https('www.dropbox.com', '/oauth2/authorize', {
    'client_id': dropboxAppKey,
    'response_type': 'code',
    'token_access_type': 'offline',
    'code_challenge_method': 'S256',
    'code_challenge': base64Url.encode(sha256.convert(ascii.encode(_verifier)).bytes).replaceAll('=', ''),
  });

  /// Returns the refresh token.
  Future<String> finish(String code) async {
    final http.Response r;
    try {
      r = await _http.post(Uri.parse(OAuthService.dropbox.tokenUrl), body: {
        ...OAuthService.dropbox.client,
        'code': code.trim(),
        'code_verifier': _verifier,
        'grant_type': 'authorization_code',
      });
    } on Exception {
      throw SyncError("Can't reach Dropbox. Check the internet connection.");
    }
    if (r.statusCode != 200) throw SyncError("Dropbox didn't accept this code. Get a new one and try again.");
    return _json(r)['refresh_token'] as String;
  }
}

/// A storage that is used with a sign-in token.
abstract class OAuthRemote extends Remote {
  OAuthRemote(this.service, this._refreshToken, {http.Client? client, this.onNewToken}) : _http = client ?? http.Client();
  final OAuthService service;
  final http.Client _http;
  String _refreshToken;

  /// Microsoft replaces the refresh token as it is used. The new one must be kept.
  final void Function(String)? onNewToken;
  String? _access;
  DateTime _expires = DateTime(0);
  Future<void>? _refreshing;

  Future<void> _refresh() => _refreshing ??= () async {
        try {
          final r = await _http.post(Uri.parse(service.tokenUrl), body: {
            ...service.client,
            'refresh_token': _refreshToken,
            'grant_type': 'refresh_token',
          }).timeout(const Duration(seconds: 60));
          final j = _json(r);
          if (r.statusCode >= 500 || r.statusCode == 429) fail(r);
          if (r.statusCode != 200) {
            throw SyncError('Sign in to ${service.name} again.', signedOut: j['error'] == 'invalid_grant');
          }
          _access = j['access_token'] as String;
          _expires = DateTime.now().add(Duration(seconds: (j['expires_in'] as int) - 60));
          if (j['refresh_token'] case final String t when t != _refreshToken) {
            _refreshToken = t;
            onNewToken?.call(t);
          }
        } finally {
          _refreshing = null;
        }
      }();

  /// Sends a request with the sign-in, and repeats it while the service is busy.
  Future<http.Response> send(String method, Uri url,
      {Uint8List? body, Map<String, String> headers = const {}, bool redirects = true}) async {
    for (var attempt = 0;; attempt++) {
      try {
        if (_access == null || DateTime.now().isAfter(_expires)) await _refresh();
        final req = http.Request(method, url)
          ..followRedirects = redirects
          ..headers.addAll({...headers, 'Authorization': 'Bearer $_access'});
        if (body != null) req.bodyBytes = body;
        final r = await http.Response.fromStream(await _http.send(req).timeout(const Duration(seconds: 60)));
        if (r.statusCode == 401 && attempt == 0) {
          _access = null;
          continue;
        }
        final busy = r.statusCode == 429 ||
            (r.statusCode >= 500 && r.statusCode != 507) ||
            (r.statusCode == 403 && r.body.contains('ateLimitExceeded'));
        if (busy && attempt < 4) {
          final wanted = int.tryParse(r.headers['retry-after'] ?? '');
          await Future<void>.delayed(
              wanted == null ? Duration(milliseconds: 500 << attempt) : Duration(seconds: wanted.clamp(1, 30)));
          continue;
        }
        if (r.statusCode == 507 ||
            (r.statusCode == 403 && r.body.contains('storageQuotaExceeded')) ||
            (r.statusCode == 409 && r.body.contains('insufficient_space'))) {
          throw SyncError('Your ${service.name} is full.');
        }
        return r;
      } on SocketException {
        _unreachable();
      } on http.ClientException {
        _unreachable();
      } on TimeoutException {
        _unreachable();
      }
    }
  }

  /// Gets a short-lived download address, which must not see the sign-in.
  Future<http.Response> download(Uri url) async {
    if (url.scheme != 'https') throw SyncError('${service.name} gave an unsafe download address.');
    try {
      return await _http.get(url).timeout(const Duration(seconds: 60));
    } on Exception {
      _unreachable();
    }
  }

  Never _unreachable() => throw SyncError("Can't reach ${service.name}. Check the internet connection.");
  Never fail(http.Response r) => throw SyncError('${service.name} answered with an error (${r.statusCode}).');

  @override
  void close() => _http.close();
}
