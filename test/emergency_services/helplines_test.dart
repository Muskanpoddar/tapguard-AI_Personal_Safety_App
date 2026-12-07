// test/emergency_services/helplines_test.dart
//
// Pins for the country helpline catalogue. The data layer
// (lib/data/constants/helplines.dart) is loaded into the
// Emergency Help screen; if a country / number regresses
// accidentally, this test will catch it.

import 'package:flutter_test/flutter_test.dart';
import 'package:tapguard/data/constants/helplines.dart';

void main() {
  group('kHelplinesByCountry', () {
    test('contains the expected country codes', () {
      expect(
        kHelplinesByCountry.keys,
        containsAll(
            <String>['IN', 'NP', 'US', 'CA', 'GB', 'IE', 'AU', 'NZ', 'EU']),
      );
    });

    test('every country has at least one helpline', () {
      for (final entry in kHelplinesByCountry.entries) {
        expect(
          entry.value.helplines,
          isNotEmpty,
          reason: '${entry.key} has no helplines',
        );
      }
    });

    test('every country has a flag + country name', () {
      for (final entry in kHelplinesByCountry.entries) {
        expect(entry.value.flag, isNotEmpty);
        expect(entry.value.countryName, isNotEmpty);
        expect(entry.value.countryCode, entry.key);
      }
    });

    test('every helpline number is digits-only and non-empty', () {
      for (final entry in kHelplinesByCountry.entries) {
        for (final h in entry.value.helplines) {
          expect(h.number, isNotEmpty, reason: '${entry.key} has blank number');
          expect(
            RegExp(r'^[0-9]+$').hasMatch(h.number),
            isTrue,
            reason:
                '${entry.key} helpline "${h.label}" number "${h.number}" must be digits-only',
          );
          expect(h.label, isNotEmpty);
        }
      }
    });

    test('India exposes the canonical helpline set', () {
      const ina = 'IN';
      final h = kHelplinesByCountry[ina]!;
      final numbers = h.helplines.map((h) => h.number).toSet();
      expect(numbers, contains('112'), reason: 'IN must include 112');
      expect(numbers, contains('100'), reason: 'IN must include Police 100');
      expect(numbers, contains('101'), reason: 'IN must include Fire 101');
      expect(numbers, contains('102'), reason: 'IN must include Ambulance 102');
      expect(numbers, contains('181'), reason: 'IN must include Women 181');
      expect(numbers, contains('1098'), reason: 'IN must include Childline 1098');
    });

    test('US exposes 911, 988, 311', () {
      final h = kHelplinesByCountry['US']!;
      final numbers = h.helplines.map((h) => h.number).toSet();
      expect(numbers, contains('911'));
      expect(numbers, contains('988'));
      expect(numbers, contains('311'));
    });

    test('GB exposes 999 and 112', () {
      final h = kHelplinesByCountry['GB']!;
      final numbers = h.helplines.map((h) => h.number).toSet();
      expect(numbers, contains('999'));
      expect(numbers, contains('112'));
    });

    test('AU exposes 000 and 112', () {
      final h = kHelplinesByCountry['AU']!;
      final numbers = h.helplines.map((h) => h.number).toSet();
      expect(numbers, contains('000'));
      expect(numbers, contains('112'));
    });

    test('EU fallback exposes 112', () {
      final h = kHelplinesByCountry['EU']!;
      final numbers = h.helplines.map((h) => h.number).toSet();
      expect(numbers, contains('112'));
    });

    test('NP exposes the Nepalese emergency set', () {
      final h = kHelplinesByCountry['NP']!;
      final numbers = h.helplines.map((h) => h.number).toSet();
      expect(numbers, contains('100'), reason: 'NP must include Police 100');
      expect(numbers, contains('101'), reason: 'NP must include Fire 101');
      expect(numbers, contains('102'),
          reason: 'NP must include Ambulance 102');
      expect(numbers, contains('103'),
          reason: 'NP must include Traffic Police 103');
      expect(numbers, contains('112'), reason: 'NP must include ERSS 112');
      expect(numbers, contains('1114'),
          reason: 'NP must include Armed Police Force 1114');
      expect(numbers, contains('1145'),
          reason: 'NP must include Women helpline 1145');
      expect(numbers, contains('1166'),
          reason: 'NP must include Mental health / crisis 1166');
    });
  });

  group('helplinesFor()', () {
    test('returns the exact preset for known codes', () {
      expect(helplinesFor('IN').countryCode, 'IN');
      expect(helplinesFor('US').countryCode, 'US');
      expect(helplinesFor('GB').countryCode, 'GB');
    });

    test('falls back to EU for unlisted EU member states', () {
      // 27 EU members — none of these are explicitly enumerated
      // in kHelplinesByCountry; they should hit the EU fallback.
      const euMembers = [
        'AT', 'BE', 'BG', 'HR', 'CY', 'CZ', 'DK', 'EE', 'FI', 'FR',
        'DE', 'GR', 'HU', 'IT', 'LV', 'LT', 'LU', 'MT', 'NL', 'PL',
        'PT', 'RO', 'SK', 'SI', 'ES', 'SE',
      ];
      for (final c in euMembers) {
        final got = helplinesFor(c);
        expect(got.countryCode, 'EU',
            reason: '$c should resolve to the EU preset');
        // EU preset must expose 112.
        expect(
          got.helplines.any((h) => h.number == '112'),
          isTrue,
          reason: '$c must expose 112 via EU fallback',
        );
      }
    });

    test('falls back to IN for unknown countries', () {
      // A small Pacific island — not in the catalogue, not in EU.
      expect(helplinesFor('FJ').countryCode, 'IN');
      expect(helplinesFor('PG').countryCode, 'IN');
      expect(helplinesFor('IS').countryCode, 'IN');
      expect(helplinesFor('NO').countryCode, 'IN');
    });

    test('falls back to IN for null', () {
      expect(helplinesFor(null).countryCode, 'IN');
    });

    test('never returns an empty preset', () {
      // Sweep through 50 random / boundary codes — screen must
      // always have something to render.
      const probes = [
        '', 'ZZ', 'XX', '?', '0', '1',
        'AX', 'BL', 'BV', 'IO', 'PN', 'TC',
        'KP', 'IR', 'SY', 'CU',
      ];
      for (final c in probes) {
        final got = helplinesFor(c);
        expect(got.helplines, isNotEmpty,
            reason: 'helplinesFor("$c") returned empty');
      }
    });
  });

  group('CountryHelplines.primary', () {
    test('is the first helpline (the unified emergency number)', () {
      expect(helplinesFor('IN').primary.number, '112');
      expect(helplinesFor('US').primary.number, '911');
      expect(helplinesFor('GB').primary.number, '999');
      expect(helplinesFor('AU').primary.number, '000');
      expect(helplinesFor('NZ').primary.number, '111');
      expect(helplinesFor('EU').primary.number, '112');
      // Nepal has no unified number that works in every district, so
      // the Police Control Room (100) is the primary.
      expect(helplinesFor('NP').primary.number, '100');
    });
  });

  group('kHelplineCountryOrder', () {
    test('every code in the order map exists', () {
      for (final code in kHelplineCountryOrder) {
        expect(kHelplinesByCountry.containsKey(code), isTrue,
            reason: '$code missing from kHelplinesByCountry');
      }
    });

    test('Nepal sits directly after India in the picker', () {
      expect(kHelplineCountryOrder[0], 'IN');
      expect(kHelplineCountryOrder[1], 'NP');
    });
  });

  group('kFallbackCountryCode', () {
    test('is IN (default market)', () {
      expect(kFallbackCountryCode, 'IN');
      expect(kHelplinesByCountry.containsKey(kFallbackCountryCode), isTrue);
    });
  });
}
