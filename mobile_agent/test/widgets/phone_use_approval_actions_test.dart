import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_agent/core/evidence/action_evidence_store.dart';
import 'package:mobile_agent/services/device_automation_provider.dart';
import 'package:mobile_agent/widgets/phone_use_approval_actions.dart';

void main() {
  testWidgets('allow and decline are mutually exclusive before a rebuild',
      (tester) async {
    var allowed = 0;
    var declined = 0;
    await tester.pumpWidget(_fixture(
      onAllow: () => allowed++,
      onDecline: () => declined++,
    ));
    final allow =
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed!;
    final decline =
        tester.widget<TextButton>(find.byType(TextButton)).onPressed!;
    allow();
    decline();
    allow();
    await tester.pump();
    expect(allowed, 1);
    expect(declined, 0);
    expect(find.text('Approval ticket consumed'), findsOneWidget);
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull);
    expect(
        tester.widget<TextButton>(find.byType(TextButton)).onPressed, isNull);
  });

  testWidgets('decline wins once and prevents approval', (tester) async {
    var allowed = 0;
    var declined = 0;
    await tester.pumpWidget(_fixture(
      onAllow: () => allowed++,
      onDecline: () => declined++,
    ));
    final allow =
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed!;
    final decline =
        tester.widget<TextButton>(find.byType(TextButton)).onPressed!;
    decline();
    allow();
    decline();
    await tester.pump();
    expect(allowed, 0);
    expect(declined, 1);
    expect(find.text('Request declined'), findsOneWidget);
  });

  testWidgets('a consumed ticket is not falsely reported as declined',
      (tester) async {
    await tester.pumpWidget(_fixture(declineAccepted: false));
    await tester.tap(find.text('Decline'));
    await tester.pump();
    expect(find.text('Approval no longer available'), findsOneWidget);
    expect(find.text('Request declined'), findsNothing);
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull);
    expect(
        tester.widget<TextButton>(find.byType(TextButton)).onPressed, isNull);
  });

  testWidgets('expiry disables both controls without a parent rebuild',
      (tester) async {
    var decisions = 0;
    await tester.pumpWidget(_fixture(
      expiresAt: DateTime.now().add(const Duration(seconds: 1)),
      onAllow: () => decisions++,
      onDecline: () => decisions++,
    ));
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('Approval expired — observe again'), findsOneWidget);
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull);
    expect(
        tester.widget<TextButton>(find.byType(TextButton)).onPressed, isNull);
    expect(decisions, 0);
  });

  testWidgets('missing expiry or ticket ID fails closed', (tester) async {
    var decisions = 0;
    for (final missingExpiry in [true, false]) {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: PhoneUseApprovalActions(
            ticketId: missingExpiry ? 'test-ticket' : '',
            expiresAt: missingExpiry
                ? null
                : DateTime.now().add(const Duration(seconds: 20)),
            consumed: false,
            externalTransaction: false,
            color: Colors.amber,
            onAllow: () => decisions++,
            onDecline: () {
              decisions++;
              return true;
            },
          ),
        ),
      ));
      expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
          isNull);
      expect(
          tester.widget<TextButton>(find.byType(TextButton)).onPressed, isNull);
    }
    expect(decisions, 0);
  });

  testWidgets(
      'new ticket resets the local decision, and dispose cancels expiry',
      (tester) async {
    await tester.pumpWidget(_fixture(ticketId: 'first'));
    await tester.tap(find.text('Decline'));
    await tester.pump();
    expect(find.text('Request declined'), findsOneWidget);
    await tester.pumpWidget(_fixture(ticketId: 'second'));
    expect(find.text('Allow once'), findsOneWidget);
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNotNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 30));
    expect(tester.takeException(), isNull);
  });

  testWidgets('stale callbacks cannot decide a replacement or disposed ticket',
      (tester) async {
    var decisions = 0;
    await tester.pumpWidget(_fixture(
      ticketId: 'old-ticket',
      onAllow: () => decisions++,
    ));
    final oldAllow =
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed!;
    await tester.pumpWidget(_fixture(
      ticketId: 'new-ticket',
      onAllow: () => decisions++,
    ));
    oldAllow();
    expect(decisions, 0);
    final newAllow =
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed!;
    await tester.pumpWidget(const SizedBox.shrink());
    newAllow();
    expect(decisions, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('renders the transaction label on a narrow surface',
      (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(_fixture(externalTransaction: true));
    expect(find.text('Confirm transaction action once'), findsOneWidget);
    expect(find.text('Decline'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('visible decline revokes the real ticket without a device call',
      (tester) async {
    final tickets = DeviceAutomationApprovalTicketStore();
    final store = ActionEvidenceStore();
    final ticket = tickets.issue(
      const DeviceAutomationRequest(
        action: DeviceAutomationActionKind.setTextRef,
        targetRef: '@e1~s1',
        text: 'controlled-private-text',
      ),
      const DeviceAutomationRiskAssessment(
        success: true,
        trusted: true,
        riskClass: DeviceAutomationRiskClass.reversible,
        policyId: 'test',
        reason: 'controlled fixture',
        previewDigest: '',
        frameDigest: '',
        targetLabel: 'Probe target',
        targetLabelHash: '',
      ),
    );
    final coordinator = DeviceAutomationCoordinator(
      provider: _NoDeviceCallsProvider(),
      approvalTickets: tickets,
      evidenceStore: store,
    );
    DeviceAutomationExecution? rejected;
    await tester.pumpWidget(_fixture(
      ticketId: ticket.id,
      expiresAt: ticket.expiresAt,
      onDecline: () => rejected = coordinator.declineApprovalTicket(ticket.id),
    ));
    await tester.tap(find.text('Decline'));
    await tester.pump();
    expect(rejected?.evidence.failureKind, 'approval_declined');
    expect(rejected?.evidence.metadata['approvalDecision'], 'declined');
    expect(tickets.consume(ticket.id), isNull);
    expect(find.text('Request declined'), findsOneWidget);
    expect(
      await coordinator.executeApprovedTicket(ticket.id, approvalId: 'stale'),
      isNull,
    );
  });
}

Widget _fixture({
  String ticketId = 'test-ticket',
  DateTime? expiresAt,
  bool externalTransaction = false,
  bool declineAccepted = true,
  VoidCallback? onAllow,
  VoidCallback? onDecline,
}) =>
    MaterialApp(
      home: Scaffold(
        body: Padding(
          padding: const EdgeInsets.all(16),
          child: PhoneUseApprovalActions(
            ticketId: ticketId,
            expiresAt:
                expiresAt ?? DateTime.now().add(const Duration(seconds: 20)),
            consumed: false,
            externalTransaction: externalTransaction,
            color: Colors.amber,
            onAllow: onAllow ?? () {},
            onDecline: () {
              onDecline?.call();
              return declineAccepted;
            },
          ),
        ),
      ),
    );

class _NoDeviceCallsProvider implements DeviceAutomationProvider {
  @override
  String get name => 'no-device-calls';

  @override
  DeviceAutomationProviderType get type =>
      DeviceAutomationProviderType.agentDeviceQa;

  @override
  Future<DeviceAutomationHealth> healthCheck() async =>
      throw StateError('Decline must not query a device');

  @override
  Future<DeviceAutomationProviderResult> execute(
          DeviceAutomationRequest request) async =>
      throw StateError('Decline must not execute a device action');
}
