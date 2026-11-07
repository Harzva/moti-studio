import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_agent/widgets/deepseek_vision_approval_dialog.dart';

void main() {
  testWidgets('approves one image without rendering request or file content',
      (tester) async {
    bool? decision;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: DeepSeekVisionApprovalDialog(
          providerLabel: 'DeepSeek Auto',
          modelLabel: 'flash-vision-test',
          imageBytes: 2048,
          onDecision: (value) => decision = value,
        ),
      ),
    ));

    expect(find.text('Provider: DeepSeek Auto'), findsOneWidget);
    expect(find.text('Observer: flash-vision-test'), findsOneWidget);
    expect(find.text('Image size: 2.0 KiB'), findsOneWidget);
    expect(find.textContaining('file name are omitted'), findsOneWidget);
    expect(find.textContaining('Phone Use'), findsOneWidget);

    await tester.tap(find.text('Analyze image once'));
    expect(decision, isTrue);
  });

  testWidgets('can keep the image on device', (tester) async {
    bool? decision;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: DeepSeekVisionApprovalDialog(
          providerLabel: 'DeepSeek Auto',
          modelLabel: 'flash-vision-test',
          imageBytes: 16,
          onDecision: (value) => decision = value,
        ),
      ),
    ));

    await tester.tap(find.text('Keep on device'));
    expect(decision, isFalse);
  });
}
