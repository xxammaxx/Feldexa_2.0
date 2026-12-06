// The production recall flag is ON by default and has an explicit disable.
@TestOn('vm')
library;

import 'package:feldexa_app/features/editor/editor_screen.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('recall reconstruction is ON by default and 0 disables it', () {
    // No dart-define in this test process: the production default applies.
    expect(recallReconstructionEnabled(), isTrue);
    expect(recallReconstructionEnabled(rawValue: ''), isTrue);
    expect(recallReconstructionEnabled(rawValue: '1'), isTrue);
    expect(recallReconstructionEnabled(rawValue: '0'), isFalse);
    expect(recallReconstructionEnabled(rawValue: ' 0 '), isFalse);
  });
}
