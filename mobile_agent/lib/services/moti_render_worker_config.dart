import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'html_render_provider.dart';

/// Connection settings for the Mac Moti Render Worker (HyperFrames MP4).
///
/// With [useSshTunnel] the phone reaches the Mac through a reverse/forward
/// tunnel on `127.0.0.1:8790`, which Android permits as cleartext loopback.
@immutable
class MotiRenderWorkerConfig {
  const MotiRenderWorkerConfig({
    this.endpointUrl = defaultEndpointUrl,
    this.authToken = '',
    this.useSshTunnel = true,
    this.fps = 30,
    this.quality = 'looks',
  });

  static const defaultEndpointUrl = 'http://127.0.0.1:8790/v1/render/html';
  static const qualityOptions = ['draft', 'looks', 'delivery'];
  static const fpsOptions = [24, 30, 60];

  final String endpointUrl;
  final String authToken;
  final bool useSshTunnel;
  final int fps;
  final String quality;

  Uri get endpointUri {
    final parsed = Uri.tryParse(endpointUrl.trim());
    if (parsed == null || !parsed.hasScheme || parsed.host.isEmpty) {
      return Uri.parse(defaultEndpointUrl);
    }
    return parsed;
  }

  bool get hasValidEndpoint {
    final parsed = Uri.tryParse(endpointUrl.trim());
    return parsed != null &&
        (parsed.scheme == 'http' || parsed.scheme == 'https') &&
        parsed.host.isNotEmpty;
  }

  HyperFramesHtmlRenderProvider toProvider({
    Duration timeout = const Duration(minutes: 5),
  }) =>
      HyperFramesHtmlRenderProvider(
        endpoint: endpointUri,
        authToken: authToken.trim().isEmpty ? null : authToken.trim(),
        timeout: timeout,
        defaultFps: fps,
        defaultQuality: quality,
      );

  MotiRenderWorkerConfig copyWith({
    String? endpointUrl,
    String? authToken,
    bool? useSshTunnel,
    int? fps,
    String? quality,
  }) =>
      MotiRenderWorkerConfig(
        endpointUrl: endpointUrl ?? this.endpointUrl,
        authToken: authToken ?? this.authToken,
        useSshTunnel: useSshTunnel ?? this.useSshTunnel,
        fps: fps ?? this.fps,
        quality: quality ?? this.quality,
      );

  @override
  bool operator ==(Object other) =>
      other is MotiRenderWorkerConfig &&
      other.endpointUrl == endpointUrl &&
      other.authToken == authToken &&
      other.useSshTunnel == useSshTunnel &&
      other.fps == fps &&
      other.quality == quality;

  @override
  int get hashCode =>
      Object.hash(endpointUrl, authToken, useSshTunnel, fps, quality);

  @override
  String toString() => 'MotiRenderWorkerConfig(endpoint: $endpointUrl, '
      'auth: ${authToken.isEmpty ? 'none' : 'set'}, tunnel: $useSshTunnel, '
      'fps: $fps, quality: $quality)';
}

/// Persists [MotiRenderWorkerConfig] in [SharedPreferences].
class MotiRenderWorkerConfigStore {
  const MotiRenderWorkerConfigStore();

  static const _prefix = 'moti_render_worker.';
  static const endpointKey = '${_prefix}endpointUrl';
  static const authTokenKey = '${_prefix}authToken';
  static const useSshTunnelKey = '${_prefix}useSshTunnel';
  static const fpsKey = '${_prefix}fps';
  static const qualityKey = '${_prefix}quality';

  Future<MotiRenderWorkerConfig> load() async {
    final prefs = await SharedPreferences.getInstance();
    const defaults = MotiRenderWorkerConfig();
    final endpoint = prefs.getString(endpointKey)?.trim();
    final fps = prefs.getInt(fpsKey);
    final quality = prefs.getString(qualityKey);
    return MotiRenderWorkerConfig(
      endpointUrl: endpoint == null || endpoint.isEmpty
          ? defaults.endpointUrl
          : endpoint,
      authToken: prefs.getString(authTokenKey) ?? defaults.authToken,
      useSshTunnel: prefs.getBool(useSshTunnelKey) ?? defaults.useSshTunnel,
      fps: fps != null && MotiRenderWorkerConfig.fpsOptions.contains(fps)
          ? fps
          : defaults.fps,
      quality: quality != null &&
              MotiRenderWorkerConfig.qualityOptions.contains(quality)
          ? quality
          : defaults.quality,
    );
  }

  Future<void> save(MotiRenderWorkerConfig config) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(endpointKey, config.endpointUrl.trim());
    await prefs.setString(authTokenKey, config.authToken.trim());
    await prefs.setBool(useSshTunnelKey, config.useSshTunnel);
    await prefs.setInt(fpsKey, config.fps);
    await prefs.setString(qualityKey, config.quality);
  }

  Future<MotiRenderWorkerConfig> reset() async {
    final prefs = await SharedPreferences.getInstance();
    for (final key in [
      endpointKey,
      authTokenKey,
      useSshTunnelKey,
      fpsKey,
      qualityKey,
    ]) {
      await prefs.remove(key);
    }
    return const MotiRenderWorkerConfig();
  }
}
