enum ModelProviderPreset {
  tuimaLocal,
  mimo,
  deepSeek,
  deepSeekAuto,
  tierFlowAuto,
  anthropic,
  openAi,
  custom,
}

class ModelProviderPresetService {
  const ModelProviderPresetService._();

  static const defaultBaseUrl =
      'https://token-plan-cn.xiaomimimo.com/anthropic';
  static const defaultModel = 'mimo-v2.5-pro';
  static const tierFlowBaseUrl = 'https://cn.tierflow.ai/v1';
  static const tierFlowModel = 'auto';
  static const deepSeekFlashModel = 'deepseek-v4-flash';
  static const deepSeekProModel = 'deepseek-v4-pro';
  static const deepSeekFlashVisionModel = 'deepseek-v4-flash-vision-exp';
  static const tuimaBaseUrl = 'http://127.0.0.1:8080/v1';
  // Routing resolves this sentinel to MobileCore's health.active_model before
  // every local request. It deliberately does not pin a GGUF model in
  // MobileCode.
  static const tuimaModel = 'mobilecore-active';
  static const tuimaLocalToken = 'local';

  static String label(ModelProviderPreset preset) => switch (preset) {
        ModelProviderPreset.tuimaLocal => 'TuiMa Local',
        ModelProviderPreset.mimo => 'Mimo',
        ModelProviderPreset.deepSeek => 'DeepSeek v4',
        ModelProviderPreset.deepSeekAuto => 'DeepSeek Auto',
        ModelProviderPreset.tierFlowAuto => 'TierFlow Auto',
        ModelProviderPreset.anthropic => 'Anthropic',
        ModelProviderPreset.openAi => 'OpenAI',
        ModelProviderPreset.custom => 'Custom',
      };

  static String baseUrl(ModelProviderPreset preset) => switch (preset) {
        ModelProviderPreset.tuimaLocal => tuimaBaseUrl,
        ModelProviderPreset.mimo => defaultBaseUrl,
        ModelProviderPreset.deepSeek => 'https://api.deepseek.com',
        ModelProviderPreset.deepSeekAuto => 'https://api.deepseek.com',
        ModelProviderPreset.tierFlowAuto => tierFlowBaseUrl,
        ModelProviderPreset.anthropic => 'https://api.anthropic.com',
        ModelProviderPreset.openAi => 'https://api.openai.com/v1',
        ModelProviderPreset.custom => '',
      };

  static String model(ModelProviderPreset preset) => switch (preset) {
        ModelProviderPreset.tuimaLocal => tuimaModel,
        ModelProviderPreset.mimo => defaultModel,
        ModelProviderPreset.deepSeek => deepSeekFlashModel,
        ModelProviderPreset.deepSeekAuto => deepSeekFlashModel,
        ModelProviderPreset.tierFlowAuto => tierFlowModel,
        ModelProviderPreset.anthropic => 'claude-3-5-sonnet-latest',
        ModelProviderPreset.openAi => 'gpt-4o-mini',
        ModelProviderPreset.custom => '',
      };

  static bool isAutoRouter(ModelProviderPreset preset) =>
      preset == ModelProviderPreset.tierFlowAuto ||
      preset == ModelProviderPreset.deepSeekAuto;

  static List<String> routingModels(ModelProviderPreset preset) =>
      switch (preset) {
        ModelProviderPreset.deepSeekAuto => const [
            deepSeekFlashModel,
            deepSeekProModel,
          ],
        ModelProviderPreset.tierFlowAuto => const [tierFlowModel],
        _ => [model(preset)].where((value) => value.isNotEmpty).toList(),
      };

  static List<String> visionRoutingModels(ModelProviderPreset preset) =>
      switch (preset) {
        ModelProviderPreset.deepSeekAuto ||
        ModelProviderPreset.deepSeek =>
          const [deepSeekFlashVisionModel],
        _ => const [],
      };

  static ModelProviderPreset detect({
    required String baseUrl,
    required String model,
  }) {
    final probe = '$baseUrl $model'.toLowerCase();
    final normalizedModel = model.trim().toLowerCase();
    if (probe.contains('127.0.0.1:8080') ||
        probe.contains('localhost:8080') ||
        probe.contains('tuima') ||
        normalizedModel == tuimaModel) {
      return ModelProviderPreset.tuimaLocal;
    }
    if (probe.contains('tierflow') || normalizedModel == tierFlowModel) {
      return ModelProviderPreset.tierFlowAuto;
    }
    if (probe.contains('xiaomimimo') || probe.contains('mimo-')) {
      return ModelProviderPreset.mimo;
    }
    if (probe.contains('deepseek-auto') || probe.contains('deepseek v4 auto')) {
      return ModelProviderPreset.deepSeekAuto;
    }
    if (probe.contains('deepseek')) {
      return ModelProviderPreset.deepSeek;
    }
    if (probe.contains('anthropic') || probe.contains('claude')) {
      return ModelProviderPreset.anthropic;
    }
    if (probe.contains('openai') || probe.contains('gpt-')) {
      return ModelProviderPreset.openAi;
    }
    return ModelProviderPreset.custom;
  }

  static List<ModelProviderPreset> get composerChoices => const [
        ModelProviderPreset.tuimaLocal,
        ModelProviderPreset.mimo,
        ModelProviderPreset.deepSeek,
        ModelProviderPreset.deepSeekAuto,
        ModelProviderPreset.tierFlowAuto,
        ModelProviderPreset.openAi,
        ModelProviderPreset.anthropic,
        ModelProviderPreset.custom,
      ];

  // ── CodingDINO 27B (vLLM, OpenAI-compatible) Vision-to-HTML profile ──
  //
  // `home_screen.dart` switches exhaustively on [ModelProviderPreset], so
  // CodingDINO is exposed as a profile on top of the `custom` preset rather
  // than as a new enum value.

  static const codingDinoLabel = 'CodingDINO 27B (vLLM)';
  static const codingDinoBaseUrl = 'http://127.0.0.1:8000/v1';
  static const codingDinoModel = 'CodingDINO-27B';
  static const codingDinoProfile = VisionPresetProfile(
    id: 'codingdino-vllm',
    label: codingDinoLabel,
    preset: ModelProviderPreset.custom,
    baseUrl: codingDinoBaseUrl,
    model: codingDinoModel,
    apiStyle: 'openai',
    chatCompletionsPath: '/chat/completions',
    supportsVision: true,
  );

  static bool isCodingDinoEndpoint({String baseUrl = '', String model = ''}) {
    final probe = '$baseUrl $model'.toLowerCase();
    return probe.contains('codingdino') || probe.contains('coding-dino');
  }

  /// Vision-capable profiles for screenshot/poster -> motion HTML.
  static List<VisionPresetProfile> get visionProfiles =>
      const [codingDinoProfile];

  static VisionPresetProfile? detectVisionProfile({
    required String baseUrl,
    required String model,
  }) =>
      isCodingDinoEndpoint(baseUrl: baseUrl, model: model)
          ? codingDinoProfile
          : null;

  /// Like [visionRoutingModels], but also recognises CodingDINO endpoints
  /// configured through the `custom` preset.
  static List<String> visionRoutingModelsFor({
    required ModelProviderPreset preset,
    String baseUrl = '',
    String model = '',
  }) {
    if (isCodingDinoEndpoint(baseUrl: baseUrl, model: model)) {
      final trimmed = model.trim();
      return [trimmed.isEmpty ? codingDinoModel : trimmed];
    }
    return visionRoutingModels(preset);
  }

  // ── Qwen Token Plan (OpenAI-compatible, key-free preset) ──────────────
  //
  // API keys are NEVER hardcoded here; callers supply their own key at runtime
  // from user input / SecureStorage / SharedPreferences.

  static const qwenTokenPlanLabel = 'Qwen Token Plan';
  static const qwenTokenPlanBaseUrl =
      'https://token-plan.maas.qianwenaiapi.com/compatible-mode/v1';
  static const qwenTokenPlanDefaultModel = 'qwen4-max';
  static const qwenTokenPlanModels = <String>[
    'qwen4-max',
    'qwen3.8-max',
    'qwen3.8-flash',
    'qwen3.7-max',
    'deepseek-v4-pro',
    'glm-5.4',
    'auto',
  ];

  static bool isQwenTokenPlanEndpoint(String baseUrl) {
    final normalized = baseUrl.trim().toLowerCase();
    return normalized.contains('token-plan.maas.qianwenaiapi.com') ||
        normalized.contains('qianwenaiapi.com');
  }

  static String qwenTokenPlanChatCompletionsUrl([String? baseUrl]) {
    final raw = (baseUrl == null || baseUrl.trim().isEmpty)
        ? qwenTokenPlanBaseUrl
        : baseUrl.trim();
    final trimmed = raw.endsWith('/') ? raw.substring(0, raw.length - 1) : raw;
    if (trimmed.endsWith('/chat/completions')) return trimmed;
    return '$trimmed/chat/completions';
  }
}

/// A vision model profile layered on an existing [ModelProviderPreset].
class VisionPresetProfile {
  const VisionPresetProfile({
    required this.id,
    required this.label,
    required this.preset,
    required this.baseUrl,
    required this.model,
    required this.apiStyle,
    required this.chatCompletionsPath,
    this.supportsVision = true,
  });

  final String id;
  final String label;
  final ModelProviderPreset preset;
  final String baseUrl;
  final String model;

  /// `openai` means `POST <baseUrl>/chat/completions` with `image_url` parts.
  final String apiStyle;
  final String chatCompletionsPath;
  final bool supportsVision;

  String get chatCompletionsUrl => '$baseUrl$chatCompletionsPath';
}
