import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_agent/services/html_render_provider.dart';
import 'package:mobile_agent/services/moti_render_worker_config.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('defaults target the SSH-tunnelled Mac worker', () {
    const config = MotiRenderWorkerConfig();
    expect(config.endpointUrl, 'http://127.0.0.1:8790/v1/render/html');
    expect(config.authToken, '');
    expect(config.useSshTunnel, true);
    expect(config.fps, 30);
    expect(config.quality, 'looks');
    expect(config.hasValidEndpoint, true);
  });

  test('toProvider builds a HyperFrames provider with options', () {
    const config = MotiRenderWorkerConfig(
      endpointUrl: 'http://10.0.2.2:9000/v1/render/html',
      authToken: '  token  ',
      fps: 60,
      quality: 'delivery',
    );
    final provider = config.toProvider();
    expect(provider, isA<HyperFramesHtmlRenderProvider>());
    expect(provider.endpoint.toString(), 'http://10.0.2.2:9000/v1/render/html');
    expect(provider.authToken, 'token');
    expect(provider.defaultFps, 60);
    expect(provider.defaultQuality, 'delivery');
    expect(provider.outputFormat, HtmlRenderFormat.mp4);
    expect(const MotiRenderWorkerConfig(authToken: ' ').toProvider().authToken,
        isNull);
  });

  test('invalid endpoint falls back to the default URI', () {
    const config = MotiRenderWorkerConfig(endpointUrl: 'not a url');
    expect(config.hasValidEndpoint, false);
    expect(config.endpointUri.toString(),
        MotiRenderWorkerConfig.defaultEndpointUrl);
  });

  test('store round-trips, validates and resets', () async {
    const store = MotiRenderWorkerConfigStore();
    expect(await store.load(), const MotiRenderWorkerConfig());

    const custom = MotiRenderWorkerConfig(
      endpointUrl: 'http://127.0.0.1:8791/v1/render/html',
      authToken: 'abc',
      useSshTunnel: false,
      fps: 24,
      quality: 'draft',
    );
    await store.save(custom);
    expect(await store.load(), custom);

    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(MotiRenderWorkerConfigStore.fpsKey, 17);
    await prefs.setString(MotiRenderWorkerConfigStore.qualityKey, 'ultra');
    final sanitized = await store.load();
    expect(sanitized.fps, 30);
    expect(sanitized.quality, 'looks');

    expect(await store.reset(), const MotiRenderWorkerConfig());
    expect(await store.load(), const MotiRenderWorkerConfig());
  });

  test('copyWith keeps unspecified fields', () {
    const config = MotiRenderWorkerConfig(authToken: 'sk-secret-123');
    final updated = config.copyWith(fps: 60);
    expect(updated.fps, 60);
    expect(updated.authToken, 'sk-secret-123');
    expect(updated.toString(), isNot(contains('sk-secret-123')));
  });
}
