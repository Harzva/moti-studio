import 'deepseek_flash_vision_service.dart';

/// Production pre-picker gate for managed DeepSeek Vision attachments.
///
/// Capability is checked before [picker] is invoked, so a disabled or
/// unreachable relay cannot cause the platform picker to open or media bytes
/// to be selected for cloud handling.
class DeepSeekVisionPickerGate {
  const DeepSeekVisionPickerGate(this.service);

  final DeepSeekFlashVisionService service;

  Future<T> pickIfEnabled<T>({
    required Future<T> Function() picker,
  }) async {
    if (!await service.checkManagedRelayVisionCapability()) {
      throw const DeepSeekVisionException(
        'vision_relay_not_enabled',
        'Managed relay has not enabled the verified vision model.',
      );
    }
    return picker();
  }
}
