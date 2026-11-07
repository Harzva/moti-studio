import 'package:flutter/material.dart';

class DeepSeekVisionApprovalDialog extends StatelessWidget {
  const DeepSeekVisionApprovalDialog({
    super.key,
    required this.providerLabel,
    required this.modelLabel,
    required this.imageBytes,
    required this.onDecision,
  });

  final String providerLabel;
  final String modelLabel;
  final int imageBytes;
  final ValueChanged<bool> onDecision;

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Cloud image approval'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'The selected image will leave this device for one visual observation request. The structured observation may then be sent once to DeepSeek Pro for judgment.',
            ),
            const SizedBox(height: 12),
            Text('Provider: $providerLabel'),
            Text('Observer: $modelLabel'),
            Text('Image size: ${_formatBytes(imageBytes)}'),
            const SizedBox(height: 12),
            const Text(
              'The image, prompt, response text, credentials, and file name are omitted from ActionEvidence. This approval never authorizes Phone Use, login, payment, ordering, or clicks.',
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => onDecision(false),
            child: const Text('Keep on device'),
          ),
          FilledButton(
            onPressed: () => onDecision(true),
            child: const Text('Analyze image once'),
          ),
        ],
      );
}

String _formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  final kib = bytes / 1024;
  if (kib < 1024) return '${kib.toStringAsFixed(1)} KiB';
  return '${(kib / 1024).toStringAsFixed(1)} MiB';
}
