import 'dart:async';

import 'package:flutter/material.dart';

/// Visible one-shot controls; the ticket store remains the authority at dispatch.
class PhoneUseApprovalActions extends StatefulWidget {
  const PhoneUseApprovalActions({
    super.key,
    required this.ticketId,
    required this.expiresAt,
    required this.consumed,
    required this.externalTransaction,
    required this.color,
    required this.onAllow,
    required this.onDecline,
    this.declined = false,
  });

  final String ticketId;
  final DateTime? expiresAt;
  final bool consumed;
  final bool declined;
  final bool externalTransaction;
  final Color color;
  final VoidCallback onAllow;
  final bool Function() onDecline;

  @override
  State<PhoneUseApprovalActions> createState() =>
      _PhoneUseApprovalActionsState();
}

class _PhoneUseApprovalActionsState extends State<PhoneUseApprovalActions> {
  Timer? _expiryTimer;
  bool _expired = false;
  bool _submitted = false;
  bool _declined = false;
  bool _declineUnavailable = false;

  @override
  void initState() {
    super.initState();
    _scheduleExpiry();
  }

  @override
  void didUpdateWidget(covariant PhoneUseApprovalActions oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.ticketId != widget.ticketId ||
        oldWidget.expiresAt != widget.expiresAt) {
      _submitted = false;
      _declined = false;
      _declineUnavailable = false;
      _scheduleExpiry();
    }
  }

  void _scheduleExpiry() {
    _expiryTimer?.cancel();
    final remaining = widget.expiresAt?.difference(DateTime.now());
    _expired = widget.ticketId.isEmpty ||
        remaining == null ||
        remaining <= Duration.zero;
    if (!_expired) {
      _expiryTimer = Timer(remaining!, () {
        if (mounted) setState(() => _expired = true);
      });
    }
  }

  bool get _resolved => widget.consumed || widget.declined || _submitted;

  void _submit({required String ticketId, required bool decline}) {
    if (!mounted || widget.ticketId != ticketId) return;
    // Recheck time even if a timer was delayed while the app was backgrounded.
    if (_resolved ||
        _expired ||
        widget.expiresAt?.isAfter(DateTime.now()) != true) {
      if (!_resolved && mounted) setState(() => _expired = true);
      return;
    }
    _expiryTimer?.cancel();
    setState(() {
      _submitted = true;
    });
    if (decline) {
      final revoked = widget.onDecline();
      if (mounted) {
        setState(() {
          _declined = revoked;
          _declineUnavailable = !revoked;
        });
      }
    } else {
      widget.onAllow();
    }
  }

  @override
  void dispose() {
    _expiryTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ticketId = widget.ticketId;
    final disabled = _resolved || _expired;
    final declined = widget.declined || _declined;
    final label = declined
        ? 'Request declined'
        : _declineUnavailable
            ? 'Approval no longer available'
            : _resolved
                ? 'Approval ticket consumed'
                : _expired
                    ? 'Approval expired — observe again'
                    : widget.externalTransaction
                        ? 'Confirm transaction action once'
                        : 'Allow once';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FilledButton.icon(
          style: FilledButton.styleFrom(
            backgroundColor: widget.color,
            foregroundColor: Colors.white,
          ),
          onPressed: disabled
              ? null
              : () => _submit(ticketId: ticketId, decline: false),
          icon: Icon(
            disabled ? Icons.lock_clock_outlined : Icons.verified_user_outlined,
            size: 16,
          ),
          label: Text(label),
        ),
        const SizedBox(height: 4),
        TextButton.icon(
          onPressed: disabled
              ? null
              : () => _submit(ticketId: ticketId, decline: true),
          icon: const Icon(Icons.block_outlined, size: 16),
          label: const Text('Decline'),
        ),
      ],
    );
  }
}
