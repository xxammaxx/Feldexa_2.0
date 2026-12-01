// The single keyword -> §3.2 type truth for the production typing.
//
// The key vocabulary itself is `SuggestionSchema.keywordLexiconV1` (the §3.1
// lexicon v1, single source of truth). This module only publishes the
// documented §3.2 classification of those keys, so the field typing and the
// confidence keyword-match bonus read one table instead of restating classes.
// It contains no proximity, ownership, OCR call, or I/O.

/// The §3.2 type class of one keyword lexicon entry.
enum KeywordClass {
  /// Forces `date` at the label-keyword step.
  date,

  /// Forces `number` at the label-keyword step.
  number,

  /// Forces `text` because the field keeps leading zeros or formatting.
  textNumeric,

  /// Forces `text` because the label is date-guarded and must not become date.
  textDateGuard,

  /// Forces `signature` at the label-keyword step.
  signature,

  /// Supplies evidence only; geometry or the default decides the type.
  neutral,
}

/// The documented §3.2 classification of the v1 lexicon entries.
const Map<String, KeywordClass> _keywordClasses = <String, KeywordClass>{
  // Date keywords.
  'geburtsdatum': KeywordClass.date,
  'datum': KeywordClass.date,
  'jahr': KeywordClass.date,
  // Explicit numeric keywords.
  'betrag': KeywordClass.number,
  'summe': KeywordClass.number,
  'hoehe': KeywordClass.number,
  'miete': KeywordClass.number,
  'iban': KeywordClass.number,
  'steuernummer': KeywordClass.number,
  // §3.2 names only plz and telefon as numeric-looking text fields.
  'plz': KeywordClass.textNumeric,
  'telefon': KeywordClass.textNumeric,
  // The §3.2 date-guarded labels must never become a fake date.
  'monat': KeywordClass.textDateGuard,
  'zeitraum': KeywordClass.textDateGuard,
  'von': KeywordClass.textDateGuard,
  'bis': KeywordClass.textDateGuard,
  // Signature keywords.
  'unterschrift': KeywordClass.signature,
  'datum/unterschrift': KeywordClass.signature,
  // Neutral identity/address/bank/reference/dialog words.
  'name': KeywordClass.neutral,
  'vorname': KeywordClass.neutral,
  'nachname': KeywordClass.neutral,
  'familienname': KeywordClass.neutral,
  'geburtsort': KeywordClass.neutral,
  'straße': KeywordClass.neutral,
  'strasse': KeywordClass.neutral,
  'hausnummer': KeywordClass.neutral,
  'ort': KeywordClass.neutral,
  'wohnort': KeywordClass.neutral,
  // §3.2 does not authorize forced text for these two synonyms.
  'postleitzahl': KeywordClass.neutral,
  'telefax': KeywordClass.neutral,
  'e-mail': KeywordClass.neutral,
  'email': KeywordClass.neutral,
  'bic': KeywordClass.neutral,
  'bank': KeywordClass.neutral,
  'konto': KeywordClass.neutral,
  'steuer-id': KeywordClass.neutral,
  'aktenzeichen': KeywordClass.neutral,
  'geschäftszeichen': KeywordClass.neutral,
  'antrag': KeywordClass.neutral,
};

/// The §3.2 type that keyword lexicon entry [key] forces, or null.
///
/// Null means the entry is neutral (it supplies evidence but states no type) or
/// does not belong to lexicon v1.
String? keywordForcedType(String key) {
  switch (_keywordClasses[key]) {
    case KeywordClass.date:
      return 'date';
    case KeywordClass.number:
      return 'number';
    case KeywordClass.textNumeric:
    case KeywordClass.textDateGuard:
      return 'text';
    case KeywordClass.signature:
      return 'signature';
    case KeywordClass.neutral:
    case null:
      return null;
  }
}

/// Whether any `keyword_<key>` cue in [cues] forces [proposedType].
bool keywordMatchesType(Iterable<String> cues, String proposedType) {
  for (final String cue in cues) {
    if (!cue.startsWith('keyword_')) {
      continue;
    }
    final String key = cue.substring('keyword_'.length);
    if (keywordForcedType(key) == proposedType) {
      return true;
    }
  }
  return false;
}
