import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_agent/widgets/moti_brand_mark.dart';

void main() {
  group('MotiBrandMark', () {
    testWidgets('renders 28x28 vector CustomPaint by default without wordmark',
        (tester) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: MotiBrandMark(),
          ),
        ),
      );

      final markFinder = find.byType(MotiBrandMark);
      expect(markFinder, findsOneWidget);
      expect(tester.getSize(markFinder), const Size(28, 28));
      expect(
        find.descendant(of: markFinder, matching: find.byType(CustomPaint)),
        findsOneWidget,
      );
      expect(find.text('Moti'), findsNothing);
      expect(find.bySemanticsLabel('Moti'), findsOneWidget);
    });

    testWidgets('respects custom sizes including compact 20px and 26px',
        (tester) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                MotiBrandMark(key: Key('mark-20'), size: 20),
                MotiBrandMark(key: Key('mark-26'), size: 26),
                MotiBrandMark(key: Key('mark-64'), size: 64),
              ],
            ),
          ),
        ),
      );

      expect(
        tester.getSize(find.byKey(const Key('mark-20'))),
        const Size(20, 20),
      );
      expect(
        tester.getSize(find.byKey(const Key('mark-26'))),
        const Size(26, 26),
      );
      expect(
        tester.getSize(find.byKey(const Key('mark-64'))),
        const Size(64, 64),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('shows Moti wordmark when showWordmark is true',
        (tester) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: DefaultTextStyle(
            style: TextStyle(color: Color(0xFFF8FAFC)),
            child: Center(
              child: MotiBrandMark(size: 32, showWordmark: true),
            ),
          ),
        ),
      );

      final markFinder = find.byType(MotiBrandMark);
      expect(markFinder, findsOneWidget);
      expect(find.text('Moti'), findsOneWidget);
      expect(
        find.descendant(of: markFinder, matching: find.byType(CustomPaint)),
        findsOneWidget,
      );
      expect(tester.getSize(markFinder).width, greaterThan(32));
      expect(tester.takeException(), isNull);
    });

    testWidgets('renders cleanly in light surface without overflow at 376px',
        (tester) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: DefaultTextStyle(
            style: TextStyle(color: Color(0xFF0F0F1F)),
            child: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 376,
                child: Row(
                  children: [
                    MotiBrandMark(size: 26, showWordmark: true),
                  ],
                ),
              ),
            ),
          ),
        ),
      );

      expect(find.text('Moti'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
