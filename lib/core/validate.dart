// Checks for phone and vehicle registration numbers (the server checks the same in neon/functions/api.ts).

/// An Indian mobile number as its 10 digits ("+91 98400-12345", "098400 12345" → "9840012345"), or a number of
/// another country as "+44…". null = not a valid mobile number.
String? mobileNo(String s) {
  final t = s.trim();
  if (!RegExp(r'^\+?[\d\s()-]+$').hasMatch(t)) return null;
  var d = t.replaceAll(RegExp(r'\D'), '');
  if (t.startsWith('+') && !d.startsWith('91')) return RegExp(r'^[1-9]\d{7,14}$').hasMatch(d) ? '+$d' : null;
  if (d.length == 12 && d.startsWith('91')) d = d.substring(2);
  if (d.length == 11 && d.startsWith('0')) d = d.substring(1);
  return RegExp(r'^[6-9]\d{9}$').hasMatch(d) ? d : null;
}

/// Error text for a box with one or more mobile numbers, separated by commas ('' = fine; empty is fine too).
String mobilesErr(String s) {
  if (s.trim().isEmpty) return '';
  for (final p in s.split(',')) {
    if (p.trim().isEmpty) continue;
    if (mobileNo(p) == null) return '“${p.trim()}” is not a valid mobile number (10 digits, starting with 6–9)';
  }
  return '';
}

/// The numbers of such a box, tidied: "9840012345, 9840054321".
String mobilesTidy(String s) => s.split(',').map(mobileNo).whereType<String>().join(', ');

/// Error text for an office number: mobile, landline, toll-free or a short helpline number.
String officePhoneErr(String s) {
  for (final p in s.split(',')) {
    final t = p.trim();
    if (t.isEmpty) continue;
    final n = t.replaceAll(RegExp(r'\D'), '').length;
    if (!RegExp(r'^\+?[\d\s()-]+$').hasMatch(t) || n < 3 || n > 15) return '“$t” is not a valid phone number';
  }
  return '';
}

const _rto = {
  'AN', 'AP', 'AR', 'AS', 'BR', 'CG', 'CH', 'DD', 'DL', 'DN', 'GA', 'GJ', 'HP', 'HR', 'JH', 'JK', 'KA', 'KL', 'LA', 'LD',
  'MH', 'ML', 'MN', 'MP', 'MZ', 'NL', 'OD', 'OR', 'PB', 'PY', 'RJ', 'SK', 'TG', 'TN', 'TR', 'TS', 'UA', 'UK', 'UP', 'WB', //
};

/// An Indian registration number written the usual way: "ga03ab1234" → "GA 03 AB 1234", and the Bharat series
/// "22bh1234aa" → "22 BH 1234 AA". null = not valid.
String? vehicleNo(String s) {
  final t = s.toUpperCase().replaceAll(RegExp(r'[\s.-]'), '');
  final bh = RegExp(r'^(\d{2})BH(\d{4})([A-Z]{1,2})$').firstMatch(t);
  if (bh != null) return '${bh.group(1)} BH ${bh.group(2)} ${bh.group(3)}';
  final m = RegExp(r'^([A-Z]{2})(\d{1,2})([A-Z]{0,3})(\d{4})$').firstMatch(t);
  if (m == null || !_rto.contains(m.group(1)) || m.group(4) == '0000') return null;
  final l = m.group(3) ?? '';
  // Delhi writes the vehicle's class with the office number: DL 3C AB 1234
  if (m.group(1) == 'DL' && l.length == 3) return 'DL ${m.group(2)}${l[0]} ${l.substring(1)} ${m.group(4)}';
  return [m.group(1), m.group(2), m.group(3), m.group(4)].whereType<String>().where((x) => x.isNotEmpty).join(' ');
}

/// Error text for a registration number ('' = fine; empty is fine too).
String vehicleErr(String s) =>
    s.trim().isEmpty || vehicleNo(s) != null ? '' : 'Not a valid number. Example: GA 03 AB 1234 or 22 BH 1234 AA';
