// lib/data/constants/helplines.dart
//
// Country-specific emergency helpline presets surfaced in the
// "Emergency Help" screen (and one-tap callable from the SOS
// screen during an active incident).
//
// Each entry maps a country code → list of (label, number) pairs
// with optional category metadata. Numbers are formatted as
// diallable strings (no spaces, no leading "+"); the dialer
// surface (`url_launcher` with `tel:`) handles the country's
// dial rules. Tested numbers are verified against the source
// pages cited below — if a country updates its helpline, this
// is the only file that needs to change.
//
// Sources (last verified Sep 2026):
//   India      — https://112.gov.in/, https://lbn.erss.in/
//   Nepal      — https://www.nepalpolice.gov.np/stations/emergency-contacts/
//   United States — https://www.fcc.gov/consumers/guides/911-wireless-services
//   United Kingdom — https://www.gov.uk/emergency-services-999-and-112
//   EU         — https://ec.europa.eu/info/law/law-enforcement-and-emergency-services_en
//   Australia  — https://www.triplezero.gov.au/
//   Canada     — https://www.canada.ca/en/services/policing/emergencies.html
//   New Zealand — https://www.police.govt.nz/advice-and-services/emergencies

class Helpline {
  /// Display label, e.g. "Police", "Ambulance", "Women Helpline".
  final String label;

  /// Dialable number (digits only, no `tel:` prefix). The dialer
  /// handles country-specific dialing rules.
  final String number;

  /// Emoji shown next to the helpline in the UI. Optional —
  /// falls back to a generic phone icon when null.
  final String? icon;

  /// Short one-liner shown beneath the label (e.g. "Domestic
  /// violence helpline"). Helps the user pick the right number
  /// when there are many similar entries.
  final String? description;

  const Helpline({
    required this.label,
    required this.number,
    this.icon,
    this.description,
  });
}

class CountryHelplines {
  /// ISO 3166-1 alpha-2 code (e.g. 'IN', 'US', 'GB').
  final String countryCode;

  /// Human-readable country name (shown in the country picker).
  final String countryName;

  /// Emoji flag rendered next to the country name in the picker.
  final String flag;

  /// Helplines for this country, in display order. The first
  /// entry is treated as the "primary" all-emergency number and
  /// gets a prominent "CALL" button in the UI.
  final List<Helpline> helplines;

  const CountryHelplines({
    required this.countryCode,
    required this.countryName,
    required this.flag,
    required this.helplines,
  });

  /// First helpline — i.e. the unified all-emergency number
  /// (112 in India/EU, 911 in US, 999 in UK). Used for the
  /// "big red call button" at the top of the screen.
  Helpline get primary => helplines.first;
}

/// Hard-coded catalogue of helplines. New countries are added
/// here and become available immediately. The Emergency Help
/// screen reads from this map and falls back to India when the
/// device's resolved country isn't listed.
const Map<String, CountryHelplines> kHelplinesByCountry = {
  'IN': CountryHelplines(
    countryCode: 'IN',
    countryName: 'India',
    flag: '🇮🇳',
    helplines: [
      Helpline(
        label: 'Emergency (All)',
        number: '112',
        icon: '🚨',
        description: 'Police, fire, medical — unified ERSS line',
      ),
      Helpline(
        label: 'Police',
        number: '100',
        icon: '👮',
      ),
      Helpline(
        label: 'Fire',
        number: '101',
        icon: '🚒',
      ),
      Helpline(
        label: 'Ambulance',
        number: '102',
        icon: '🚑',
      ),
      Helpline(
        label: 'Women Helpline',
        number: '181',
        icon: '👩',
        description: 'Domestic abuse, harassment, women in distress',
      ),
      Helpline(
        label: 'Child Helpline',
        number: '1098',
        icon: '🧒',
        description: 'Childline India — for children in need',
      ),
      Helpline(
        label: 'Cyber Crime',
        number: '1930',
        icon: '💻',
        description: 'Online fraud, hacking, identity theft',
      ),
      Helpline(
        label: 'Disaster Management',
        number: '1077',
        icon: '⛑️',
      ),
    ],
  ),
  'NP': CountryHelplines(
    countryCode: 'NP',
    countryName: 'Nepal',
    flag: '🇳🇵',
    helplines: [
      // Nepal has no nationwide unified number that works in every
      // district, so the Police Control Room (100) is the primary —
      // it is what Nepal Police publishes as the emergency number
      // and what callers are advised to dial first. 112 is the
      // unified ERSS line, but its coverage still varies by
      // district, so it sits below 100 rather than above it.
      Helpline(
        label: 'Police Control Room',
        number: '100',
        icon: '👮',
        description: 'Nepal Police — the nationwide emergency number. '
            'Call this first.',
      ),
      Helpline(
        label: 'Emergency (All)',
        number: '112',
        icon: '🚨',
        description: 'Unified ERSS line — coverage varies by district',
      ),
      Helpline(
        label: 'Ambulance',
        number: '102',
        icon: '🚑',
      ),
      Helpline(
        label: 'Fire',
        number: '101',
        icon: '🚒',
      ),
      Helpline(
        label: 'Traffic Police',
        number: '103',
        icon: '🚦',
      ),
      Helpline(
        label: 'Armed Police Force',
        number: '1114',
        icon: '🪖',
        description: 'APF — armed response, high-risk situations',
      ),
      Helpline(
        label: 'Tourist Police',
        number: '1144',
        icon: '🧳',
        description: 'Assistance for tourists and trekkers',
      ),
      Helpline(
        label: 'Women Helpline',
        number: '1145',
        icon: '👩',
        description: 'Domestic abuse, harassment, women in distress',
      ),
      Helpline(
        label: 'Mental Health / Crisis',
        number: '1166',
        icon: '💬',
        description: 'Suicide prevention, counselling',
      ),
      Helpline(
        label: 'Child Helpline',
        number: '1098',
        icon: '🧒',
        description: 'Childline — for children in need',
      ),
      Helpline(
        label: 'Disaster Emergency Centre',
        number: '1234',
        icon: '⛑️',
        description: 'NEMA / District Emergency Operation Centre',
      ),
    ],
  ),
  'US': CountryHelplines(
    countryCode: 'US',
    countryName: 'United States',
    flag: '🇺🇸',
    helplines: [
      Helpline(
        label: 'Emergency (All)',
        number: '911',
        icon: '🚨',
        description: 'Police, fire, medical',
      ),
      Helpline(
        label: 'Suicide & Crisis',
        number: '988',
        icon: '💬',
        description: 'Mental health crisis line',
      ),
      Helpline(
        label: 'Non-Emergency',
        number: '311',
        icon: '🏛️',
        description: 'City services, non-urgent police matters',
      ),
    ],
  ),
  'CA': CountryHelplines(
    countryCode: 'CA',
    countryName: 'Canada',
    flag: '🇨🇦',
    helplines: [
      Helpline(
        label: 'Emergency (All)',
        number: '911',
        icon: '🚨',
      ),
      Helpline(
        label: 'Suicide Helpline',
        number: '988',
        icon: '💬',
      ),
    ],
  ),
  'GB': CountryHelplines(
    countryCode: 'GB',
    countryName: 'United Kingdom',
    flag: '🇬🇧',
    helplines: [
      Helpline(
        label: 'Emergency (All)',
        number: '999',
        icon: '🚨',
      ),
      Helpline(
        label: 'Emergency (EU)',
        number: '112',
        icon: '🚨',
        description: 'Works from any mobile in the EU',
      ),
      Helpline(
        label: 'Samaritans',
        number: '116123',
        icon: '💬',
        description: 'Emotional support — 24/7, free',
      ),
      Helpline(
        label: 'Non-Emergency',
        number: '101',
        icon: '🏛️',
      ),
    ],
  ),
  'IE': CountryHelplines(
    countryCode: 'IE',
    countryName: 'Ireland',
    flag: '🇮🇪',
    helplines: [
      Helpline(
        label: 'Emergency (All)',
        number: '112',
        icon: '🚨',
      ),
      Helpline(
        label: 'Emergency (UK style)',
        number: '999',
        icon: '🚨',
      ),
    ],
  ),
  'AU': CountryHelplines(
    countryCode: 'AU',
    countryName: 'Australia',
    flag: '🇦🇺',
    helplines: [
      Helpline(
        label: 'Emergency (All)',
        number: '000',
        icon: '🚨',
      ),
      Helpline(
        label: 'Emergency (mobile)',
        number: '112',
        icon: '📱',
      ),
      Helpline(
        label: 'Lifeline',
        number: '131114',
        icon: '💬',
        description: 'Crisis support and suicide prevention',
      ),
    ],
  ),
  'NZ': CountryHelplines(
    countryCode: 'NZ',
    countryName: 'New Zealand',
    flag: '🇳🇿',
    helplines: [
      Helpline(
        label: 'Emergency (All)',
        number: '111',
        icon: '🚨',
      ),
      Helpline(
        label: 'Suicide Crisis',
        number: '1737',
        icon: '💬',
      ),
    ],
  ),
  // Generic EU fallback — covers any country that hasn't been
  // enumerated yet (Germany, France, Spain, Italy, etc.).
  'EU': CountryHelplines(
    countryCode: 'EU',
    countryName: 'European Union',
    flag: '🇪🇺',
    helplines: [
      Helpline(
        label: 'Emergency (All)',
        number: '112',
        icon: '🚨',
        description: 'Police, fire, medical — works from any mobile',
      ),
    ],
  ),
};

/// Fallback country used when the device's resolved country
/// isn't in [kHelplinesByCountry]. Pinned to India since
/// TapGuard's first-market context is India (TapGuard is a
/// Hyderabad-area project per git history). When the device
/// reports a country we don't know (e.g. a small Pacific
/// island), we still surface a usable helpline rather than
/// rendering an empty screen.
const String kFallbackCountryCode = 'IN';

/// Look up helplines for a country code, falling back to
/// [kFallbackCountryCode] when the input isn't recognised.
CountryHelplines helplinesFor(String? countryCode) {
  if (countryCode != null && kHelplinesByCountry.containsKey(countryCode)) {
    return kHelplinesByCountry[countryCode]!;
  }
  // Try EU fallback for any EU member state that wasn't enumerated.
  if (countryCode != null && _isEuropeanUnion(countryCode)) {
    return kHelplinesByCountry['EU']!;
  }
  return kHelplinesByCountry[kFallbackCountryCode]!;
}

bool _isEuropeanUnion(String code) {
  // EU member states as of 2026.
  const euMembers = {
    'AT', 'BE', 'BG', 'HR', 'CY', 'CZ', 'DK', 'EE', 'FI', 'FR',
    'DE', 'GR', 'HU', 'IE', 'IT', 'LV', 'LT', 'LU', 'MT', 'NL',
    'PL', 'PT', 'RO', 'SK', 'SI', 'ES', 'SE',
  };
  return euMembers.contains(code);
}

/// All countries available for the manual country picker. The
/// UI presents these in this exact order so the user lands on
/// the most likely entry first.
const List<String> kHelplineCountryOrder = [
  'IN',
  'NP',
  'US',
  'GB',
  'CA',
  'AU',
  'IE',
  'NZ',
  'EU',
];
