// Cross-package consistency between the recognition keyword schema and the
// core SuggestionCue vocabulary.
//
// The recognition package deliberately declares no core dependency, so the
// comparison lives in the composition package, which depends on both. A
// recognition-only keyword (the T403 'hoehe'/'miete' additions) without the
// core cue token makes analysis apply fail with 'Invalid keyword cue token'.
@TestOn('vm')
library;

import 'package:feldexa_core/feldexa_core.dart';
import 'package:feldexa_recognition/src/suggestion_schema.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the recognition keyword list matches the core cue lexicon', () {
    expect(
      SuggestionSchema.keywordLexiconV1.toSet(),
      SuggestionCue.keywordLexiconV1,
    );
  });
}
