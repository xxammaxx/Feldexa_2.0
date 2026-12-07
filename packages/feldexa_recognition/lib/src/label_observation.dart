// Shared OCR label observation (extracted from the removed T053 inference).
//
// This is the OCR-boundary DTO consumed by the production stage and the field
// typing. It carries no inference logic: the label proximity and typing rules
// live in `field_typing.dart`.
//
// The constructor is the single ingestion point for OCR label text. ML Kit
// regularly reads a printed checkbox square as a leading `O`, `D`, `U`, `I`,
// `J`, `N`/`n`, `|` or `\` and fuses it to the option word (`O ja`, `Onein`,
// `DErhöhung der`, `|nein`). `normalizeLabelText` removes exactly that fused
// glyph; [LabelObservation.rawText] keeps the OCR spelling for evidence/debug
// use, while [LabelObservation.text] is the clean label every consumer sees.

import 'geometry_detector.dart' show DisplayRect;

/// One OCR word/element inside a label observation.
///
/// [rect] is the engine's own element box in page display-space points. Words
/// are additive evidence for the option-zone split; a line without words keeps
/// the proportional character estimate. The text is document content and is
/// never logged.
final class LabelWord {
  /// Creates a label word.
  const LabelWord({required this.text, required this.rect});

  /// Recognized word text, exactly as the engine delivered it.
  final String text;

  /// Element rectangle in page display-space points.
  final DisplayRect rect;
}

/// One OCR label observation with its display rectangle and confidence.
///
/// [rawText] is the OCR text as delivered by the recognizer. [text] is the
/// same text after [normalizeLabelText] removed a fused leading checkbox
/// glyph. [rect] is in page display-space points and must be finite and
/// strictly positive. [ocrConfidence] must be finite and in `0.0 ... 1.0`;
/// observations below `0.5` are ignored as non-credible.
final class LabelObservation {
  /// Creates a label observation.
  ///
  /// Throws a content-free [ArgumentError] for a non-finite or out-of-range
  /// confidence. The error never includes [rawText] or [text].
  LabelObservation({
    required String text,
    required this.rect,
    required this.ocrConfidence,
    Iterable<LabelWord> words = const <LabelWord>[],
  }) : rawText = text,
       text = normalizeOcrLabelHygiene(normalizeLabelText(text)),
       words = List<LabelWord>.unmodifiable(words) {
    if (!ocrConfidence.isFinite || ocrConfidence < 0 || ocrConfidence > 1) {
      throw ArgumentError('label confidence must be finite and within 0 ... 1');
    }
  }

  /// OCR label text exactly as the recognizer delivered it.
  ///
  /// This is evidence/debug data only; the wire format has no raw-label field,
  /// so it is never emitted in suggestions. It is never logged.
  final String rawText;

  /// Clean label text after leading checkbox-glyph normalization.
  ///
  /// Equal to [rawText] when no fused glyph was recognized.
  final String text;

  /// Label rectangle in page display-space points.
  final DisplayRect rect;

  /// OCR confidence in `0.0 ... 1.0`.
  final double ocrConfidence;

  /// Engine word/element boxes in reading order.
  ///
  /// Empty when the adapter provides no element geometry; the typing then
  /// estimates word positions from [rect] and [text]. Never mutated.
  final List<LabelWord> words;
}

/// The printed checkbox shapes ML Kit confuses with a leading character.
const Set<String> _checkboxGlyphs = <String>{
  'O',
  'D',
  'U',
  'I',
  'J',
  'N',
  'n',
  '|',
  '\\',
};

/// Whole labels that must never lose their first character.
///
/// Compared case-insensitively so that OCR all-caps (`NEIN`) is protected too.
const Set<String> _protectedLabels = <String>{
  'ort',
  'der',
  'die',
  'das',
  'in',
  'im',
  'ja',
  'nein',
};

/// First words of the printed checkbox options on the qualification forms.
///
/// The vocabulary is deliberately small and closed: it covers the yes/no,
/// gender and family-status options where a fused glyph is common. A lowercase
/// remainder outside this set is left untouched instead of being guessed.
const Set<String> _checkboxOptionWords = <String>{
  'ja',
  'nein',
  'divers',
  'weiblich',
  'männlich',
  'maennlich',
  'ledig',
  'verheiratet',
  'geschieden',
  'verwitwet',
  'getrennt',
  'eingetragene',
  'nichteheliche',
  'erstantrag',
  'weiterleistungsantrag',
  'erhöhungsantrag',
  'erhoehungsantrag',
  'erhöhung',
  'erhoehung',
  'verringerung',
  'arbeitnehmer',
  'selbständige',
  'selbstaendige',
  'beamter',
  'student',
  'rentner',
  'arbeitslos',
  'aus',
  'keine',
  'k.a.',
  'ka',
  'häuslich',
  'pflegebedürftig',
  'pflegebeduerftig',
  'folgende',
};

/// Removes one printed checkbox glyph fused to the front of an OCR label.
///
/// The glyph is removed only when the remainder is a known checkbox option
/// word (case-insensitive) or, when the glyph is separated by whitespace,
/// starts with an uppercase letter, contains a lowercase letter and is
/// therefore a plausible mixed-case label. A whole label that is itself a
/// legitimate word (`Ort`, `Der`, `Die`, `In`, `Im`, `Ja`, `Nein`) is never
/// changed; all-caps labels are left alone unless the remainder is a known
/// option word, so `NEIN` cannot become `EIN`. Requiring the whitespace for the
/// mixed-case branch keeps real acronym labels (`IBAN-Nummer`, `ID-Nummer`,
/// `USt-IdNr.`) intact; fused known options (`Onein`, `DErhöhung der`) still
/// normalize because their first word is in the closed option vocabulary.
///
/// The function is pure and deterministic and keeps trailing text verbatim.
String normalizeLabelText(String rawText) {
  final RegExpMatch? match = RegExp(
    r'^\s*([ODUIJNn|\\])(\s*)(.*)$',
    dotAll: true,
  ).firstMatch(rawText);
  if (match == null || !_checkboxGlyphs.contains(match.group(1)!)) {
    return rawText;
  }
  final String spacing = match.group(2)!;
  final String remainder = match.group(3)!;
  if (remainder.isEmpty) {
    return rawText;
  }
  final String trimmed = rawText.trim();
  if (_isProtected(trimmed)) {
    return rawText;
  }
  if (_isKnownOptionPrefix(remainder) ||
      _isControlledOptionVariant(remainder) ||
      (spacing.isNotEmpty &&
          (_isPlausibleMixedCaseLabel(remainder) ||
              _isLowercaseWord(remainder))) ||
      (spacing.isEmpty && _isDelimitedMixedCaseLabel(remainder))) {
    return remainder;
  }
  return rawText;
}

/// Controlled option variants (`ia`, `ija`, `jja`) that the typing stage maps
/// to `ja`; a leading checkbox glyph before one of them is still field ink.
bool _isControlledOptionVariant(String value) {
  return RegExp(
    r'^(ia|ija|jja|i ja|j a)$',
    caseSensitive: false,
  ).hasMatch(value.trim());
}

bool _isLowercaseWord(String value) {
  final String text = value.trimLeft();
  if (text.length < 3 || !RegExp(r'^[a-zäöüß]').hasMatch(text)) {
    return false;
  }
  return !_isProtected(text);
}

/// Whether a fused glyph is followed by a mixed-case label with a delimiter
/// in its first token (`Student/in`, `sonstige(r)`), not an acronym such as
/// `IBAN-Nummer` or a normal word such as `Datum`.
bool _isDelimitedMixedCaseLabel(String value) {
  final String text = value.trim();
  if (!RegExp(r'^[A-ZÄÖÜ]').hasMatch(text) ||
      !RegExp(r'[a-zäöüß]').hasMatch(text)) {
    return false;
  }
  final String first = text.split(RegExp(r'\s+')).first;
  if (!RegExp(r'[/()]').hasMatch(first)) {
    return false;
  }
  return !_isProtected(text);
}

/// General OCR label hygiene on top of [normalizeLabelText].
///
/// It repairs option-word and punctuation forms that the fused-glyph pass
/// cannot see: the closed `k.A.` spelling, a fused `D`/`I` before `ia`
/// (`Dia`, `Ija`), an option word merged after question punctuation
/// (`vereinbart?ja`), and duplicated closing parentheses from an OCR merge.
/// It never guesses a different option and never changes internal words.
String normalizeOcrLabelHygiene(String text) {
  String value = text.trim();
  if (value.isEmpty) {
    return value;
  }
  if (RegExp(r'^k\.?\s*a\.?$', caseSensitive: false).hasMatch(value)) {
    return 'k.A.';
  }
  final RegExpMatch? merged = RegExp(
    r'[?;:,]\s*(ja|nein)$',
    caseSensitive: false,
  ).firstMatch(value);
  if (merged != null && value.length > merged.group(0)!.length) {
    value = merged.group(1)!;
  }
  // An OCR merge can leave more closing than opening parentheses. Remove only
  // the surplus so a balanced pair stays untouched.
  final int open = value.split('(').length - 1;
  final int close = value.split(')').length - 1;
  if (close > open) {
    value = value.replaceAll('))', ')');
  }
  return value;
}

/// Removes one printed checkbox glyph fused to the front of an option word.
///
/// This is the option-zone variant of [normalizeLabelText]. The caller only
/// applies it to a word that is decoded from an OCR line crossing the
/// candidate's own printed square, so the leading glyph is field ink even
/// when the remainder is an uppercase option noun (`OImmobilien`, `Danderen`)
/// or a lowercase continuation (`Jausschließlich`). A whole protected word
/// (`Ort`, `Der`, `Die`, `In`, `Im`, `Ja`, `Nein`) keeps its first character.
///
/// The function is pure and deterministic. It never guesses beyond the first
/// glyph and never changes internal characters.
String normalizeOptionLabelText(String rawText) {
  final RegExpMatch? match = RegExp(
    r'^\s*([ODUIJNn|\\])(.*)$',
    dotAll: true,
  ).firstMatch(rawText);
  if (match == null || !_checkboxGlyphs.contains(match.group(1)!)) {
    return rawText;
  }
  final String remainder = match.group(2)!;
  if (remainder.trim().isEmpty) {
    return rawText;
  }
  if (_isProtected(rawText.trim())) {
    return rawText;
  }
  final String value = remainder.trimLeft();
  final int firstRune = value.runes.first;
  final String first = String.fromCharCode(firstRune);
  final bool startsUppercase =
      first.toUpperCase() == first && first.toLowerCase() != first;
  final bool hasLowercase = RegExp(r'[a-zäöüß]').hasMatch(value);
  // A mixed-case noun is a fused option (`OImmobilien`). A lowercase word of
  // at least three letters is a fused lower-case option (`Jausschließlich`);
  // short remainders (`as`, `er`, `ie`) and the protected words above keep
  // their first character.
  if (_isKnownOptionPrefix(remainder) ||
      (startsUppercase && hasLowercase) ||
      (value.runes.length >= 3 && hasLowercase)) {
    return remainder;
  }
  return rawText;
}

/// Whether [text] is only one printed checkbox glyph ML Kit returned as a
/// word/element.
///
/// Such a word is the square's ink, not an option label: the option-zone split
/// drops it before joining the option words. The vocabulary is the same closed
/// glyph set the line normalizer uses.
bool isCheckboxGlyphWord(String text) {
  final String trimmed = text.trim();
  return trimmed.length == 1 && _checkboxGlyphs.contains(trimmed);
}

bool _isProtected(String text) {
  final String lower = text.toLowerCase();
  for (final String word in _protectedLabels) {
    if (lower == word) {
      return true;
    }
    if (lower.startsWith(word)) {
      final int next = lower.codeUnitAt(word.length);
      final bool nextIsLetter =
          (next >= 0x61 && next <= 0x7A) || // a-z
          (next >= 0x41 && next <= 0x5A) || // A-Z
          next == 0xE4 || // ä
          next == 0xF6 || // ö
          next == 0xFC || // ü
          next == 0xDF; // ß
      if (!nextIsLetter) {
        return true;
      }
    }
  }
  return false;
}

bool _isKnownOptionPrefix(String remainder) {
  final RegExpMatch? match = RegExp(r'^\s*([^\s,;:/]+)').firstMatch(remainder);
  if (match == null) {
    return false;
  }
  final String token = match.group(1)!.toLowerCase();
  if (_checkboxOptionWords.contains(token)) {
    return true;
  }
  // `k.a.` is a known option with its own period; sentence punctuation after
  // any other option (`ja.`, `nein!`, `divers?`) is not part of the word.
  final String withoutTrailing = token.replaceFirst(RegExp(r'[.!?]+$'), '');
  return withoutTrailing != token &&
      _checkboxOptionWords.contains(withoutTrailing);
}

bool _isPlausibleMixedCaseLabel(String remainder) {
  final String value = remainder.trimLeft();
  if (value.runes.length < 2) {
    return false;
  }
  final String first = String.fromCharCode(value.runes.first);
  final bool startsUppercase =
      first.toUpperCase() == first && first.toLowerCase() != first;
  if (!startsUppercase) {
    return false;
  }
  // An all-caps label such as `DATUM` is not a glyph fusion: the remainder
  // would be `ATUM`, which has no lowercase letter to corroborate the split.
  return RegExp(r'[a-zäöüß]').hasMatch(value);
}
