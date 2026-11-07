import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_agent/services/phone_use_accessibility_service.dart';
import 'package:mobile_agent/widgets/phone_use_mode_card.dart';

void main() {
  group('PhoneUseCoordinateMapper', () {
    test('maps native accessibility screen pixels at common DPR values', () {
      const contract = PhoneUseCoordinateContract(
        sourceSpace: 'accessibility_screen_pixels',
        inputSpace: 'android_display_pixels',
        sourceWidth: 1200,
        sourceHeight: 2400,
        inputWidth: 1200,
        inputHeight: 2400,
        scaleX: 1,
        scaleY: 1,
        origin: 'top_left',
      );
      final samples = <({
        double dpr,
        Offset point,
        int x,
        int y,
      })>[
        (dpr: 1, point: const Offset(12, 34), x: 12, y: 34),
        (dpr: 2.75, point: const Offset(100, 200), x: 275, y: 550),
        (dpr: 3, point: const Offset(100, 200), x: 300, y: 600),
      ];

      for (final sample in samples) {
        final mapped = PhoneUseCoordinateMapper(
          contract: contract,
          devicePixelRatio: sample.dpr,
        ).mapFlutterLogicalPoint(sample.point);

        expect(mapped, isNotNull, reason: 'DPR ${sample.dpr}');
        expect(mapped!.x, sample.x, reason: 'DPR ${sample.dpr}');
        expect(mapped.y, sample.y, reason: 'DPR ${sample.dpr}');
      }
    });

    test('maps logical contracts without applying device pixel ratio', () {
      for (final sourceSpace in const [
        'flutter_logical_pixels',
        'flutter_logical',
        'logical_pixels',
      ]) {
        final mapped = PhoneUseCoordinateMapper(
          contract: _contract(
            sourceSpace: sourceSpace,
            sourceWidth: 400,
            sourceHeight: 800,
            inputWidth: 800,
            inputHeight: 1600,
            scaleX: 2,
            scaleY: 2,
          ),
          devicePixelRatio: 3,
        ).mapFlutterLogicalPoint(const Offset(100, 200));

        expect(mapped, isNotNull, reason: sourceSpace);
        expect(mapped!.x, 200, reason: sourceSpace);
        expect(mapped.y, 400, reason: sourceSpace);
      }
    });

    test('accepts normalized native contract names', () {
      final mapped = PhoneUseCoordinateMapper(
        contract: _contract(
          sourceSpace: '  ACCESSIBILITY_SCREEN_PIXELS  ',
        ),
        devicePixelRatio: 2,
      ).mapFlutterLogicalPoint(const Offset(10, 20));

      expect(mapped, isNotNull);
      expect(mapped!.x, 20);
      expect(mapped.y, 40);
    });

    test('rejects screenshot scaling for Flutter screen coordinates', () {
      final mapper = PhoneUseCoordinateMapper(
        contract: _contract(
          sourceSpace: 'screenshot_pixels',
          sourceWidth: 540,
          sourceHeight: 1080,
          inputWidth: 1080,
          inputHeight: 2160,
          scaleX: 2,
          scaleY: 2,
        ),
        devicePixelRatio: 3,
      );
      // A global logical point is not a point in a resized screenshot. Do not
      // accidentally multiply an already converted display point a second time.
      expect(mapper.mapFlutterLogicalPoint(const Offset(100, 200)), isNull);
    });

    test('fails closed for unknown coordinate spaces and origins', () {
      final point = const Offset(10, 20);
      expect(
        PhoneUseCoordinateMapper(
          contract: _contract(sourceSpace: 'unknown_space'),
          devicePixelRatio: 1,
        ).mapFlutterLogicalPoint(point),
        isNull,
      );
      expect(
        PhoneUseCoordinateMapper(
          contract: _contract(inputSpace: 'unknown_input_space'),
          devicePixelRatio: 1,
        ).mapFlutterLogicalPoint(point),
        isNull,
      );
      expect(
        PhoneUseCoordinateMapper(
          contract: _contract(origin: 'bottom_right'),
          devicePixelRatio: 1,
        ).mapFlutterLogicalPoint(point),
        isNull,
      );
    });

    test('fails closed for non-finite or non-positive DPR and scales', () {
      const point = Offset(10, 20);
      for (final dpr in <double>[
        double.nan,
        double.infinity,
        double.negativeInfinity,
        0.0,
        -1.0,
      ]) {
        expect(
          PhoneUseCoordinateMapper(
            contract: _contract(),
            devicePixelRatio: dpr,
          ).mapFlutterLogicalPoint(point),
          isNull,
          reason: 'DPR $dpr',
        );
      }

      for (final scaleX in <double>[
        double.nan,
        double.infinity,
        double.negativeInfinity,
        0.0,
        -1.0,
      ]) {
        expect(
          PhoneUseCoordinateMapper(
            contract: _contract(scaleX: scaleX),
            devicePixelRatio: 1,
          ).mapFlutterLogicalPoint(point),
          isNull,
          reason: 'scaleX $scaleX',
        );
      }

      for (final scaleY in <double>[
        double.nan,
        double.infinity,
        double.negativeInfinity,
        0.0,
        -1.0,
      ]) {
        expect(
          PhoneUseCoordinateMapper(
            contract: _contract(scaleY: scaleY),
            devicePixelRatio: 1,
          ).mapFlutterLogicalPoint(point),
          isNull,
          reason: 'scaleY $scaleY',
        );
      }
    });

    test('fails closed for non-finite or negative Flutter points', () {
      final mapper = PhoneUseCoordinateMapper(
        contract: _contract(),
        devicePixelRatio: 1,
      );

      for (final point in const [
        Offset(double.nan, 1),
        Offset(1, double.nan),
        Offset(double.infinity, 1),
        Offset(1, double.infinity),
        Offset(double.negativeInfinity, 1),
        Offset(1, double.negativeInfinity),
        Offset(-0.01, 1),
        Offset(1, -0.01),
      ]) {
        expect(mapper.mapFlutterLogicalPoint(point), isNull, reason: '$point');
      }
    });

    test('enforces source and target half-open boundaries', () {
      final mapper = PhoneUseCoordinateMapper(
        contract: _contract(
          sourceWidth: 10,
          sourceHeight: 10,
          inputWidth: 10,
          inputHeight: 10,
        ),
        devicePixelRatio: 1,
      );

      final topLeft = mapper.mapFlutterLogicalPoint(Offset.zero);
      expect(topLeft, isNotNull);
      expect(topLeft!.x, 0);
      expect(topLeft.y, 0);

      final justInside = mapper.mapFlutterLogicalPoint(
        const Offset(9.49, 9.49),
      );
      expect(justInside, isNotNull);
      expect(justInside!.x, 9);
      expect(justInside.y, 9);

      for (final point in const [
        Offset(10, 0),
        Offset(0, 10),
        Offset(10, 10),
      ]) {
        expect(mapper.mapFlutterLogicalPoint(point), isNull, reason: '$point');
      }
    });

    test('rejects a target boundary before rounding and after rounding', () {
      final scaledMapper = PhoneUseCoordinateMapper(
        contract: _contract(
          sourceWidth: 10,
          sourceHeight: 10,
          inputWidth: 10,
          inputHeight: 10,
          scaleX: 2,
          scaleY: 2,
        ),
        devicePixelRatio: 1,
      );
      expect(
        scaledMapper.mapFlutterLogicalPoint(const Offset(5, 1)),
        isNull,
        reason: 'inputX must be strictly below inputWidth',
      );
      expect(
        scaledMapper.mapFlutterLogicalPoint(const Offset(1, 5)),
        isNull,
        reason: 'inputY must be strictly below inputHeight',
      );

      final roundingMapper = PhoneUseCoordinateMapper(
        contract: _contract(
          sourceWidth: 10,
          sourceHeight: 10,
          inputWidth: 10,
          inputHeight: 10,
        ),
        devicePixelRatio: 1,
      );
      expect(
        roundingMapper.mapFlutterLogicalPoint(const Offset(9.6, 1)),
        isNull,
        reason: '9.6 is inside the target, but rounds to x=10',
      );
      expect(
        roundingMapper.mapFlutterLogicalPoint(const Offset(1, 9.6)),
        isNull,
        reason: '9.6 is inside the target, but rounds to y=10',
      );
    });

    test('rounds valid target pixels to the nearest display pixel', () {
      final mapped = PhoneUseCoordinateMapper(
        contract: _contract(
          sourceWidth: 20,
          sourceHeight: 20,
          inputWidth: 20,
          inputHeight: 20,
        ),
        devicePixelRatio: 1,
      ).mapFlutterLogicalPoint(const Offset(1.5, 2.5));

      expect(mapped, isNotNull);
      expect(mapped!.x, 2);
      expect(mapped.y, 3);
    });

    test('rejects zero or negative source and target dimensions', () {
      for (final sourceWidth in [0, -1]) {
        expect(
          PhoneUseCoordinateMapper(
            contract: _contract(sourceWidth: sourceWidth),
            devicePixelRatio: 1,
          ).mapFlutterLogicalPoint(const Offset(1, 1)),
          isNull,
          reason: 'sourceWidth $sourceWidth',
        );
      }
      for (final sourceHeight in [0, -1]) {
        expect(
          PhoneUseCoordinateMapper(
            contract: _contract(sourceHeight: sourceHeight),
            devicePixelRatio: 1,
          ).mapFlutterLogicalPoint(const Offset(1, 1)),
          isNull,
          reason: 'sourceHeight $sourceHeight',
        );
      }
      for (final inputWidth in [0, -1]) {
        expect(
          PhoneUseCoordinateMapper(
            contract: _contract(inputWidth: inputWidth),
            devicePixelRatio: 1,
          ).mapFlutterLogicalPoint(const Offset(1, 1)),
          isNull,
          reason: 'inputWidth $inputWidth',
        );
      }
      for (final inputHeight in [0, -1]) {
        expect(
          PhoneUseCoordinateMapper(
            contract: _contract(inputHeight: inputHeight),
            devicePixelRatio: 1,
          ).mapFlutterLogicalPoint(const Offset(1, 1)),
          isNull,
          reason: 'inputHeight $inputHeight',
        );
      }
    });
  });
}

PhoneUseCoordinateContract _contract({
  String sourceSpace = 'accessibility_screen_pixels',
  String inputSpace = 'android_display_pixels',
  int sourceWidth = 2400,
  int sourceHeight = 2400,
  int inputWidth = 2400,
  int inputHeight = 2400,
  double scaleX = 1,
  double scaleY = 1,
  String origin = 'top_left',
}) =>
    PhoneUseCoordinateContract(
      sourceSpace: sourceSpace,
      inputSpace: inputSpace,
      sourceWidth: sourceWidth,
      sourceHeight: sourceHeight,
      inputWidth: inputWidth,
      inputHeight: inputHeight,
      scaleX: scaleX,
      scaleY: scaleY,
      origin: origin,
    );
