// FEX-DE-10F2 — frozen Python parity for the graph assignment decision model.
//
// Goldens were produced by `rec-opt-graph@9131357` on the real production
// inputs: 337 T403 boxes (run 2026-12-04-label-words-r2 + Wohngeldantrag.pdf)
// and 333 corrected-GT Benchmark-B boxes (smoke-2forms-r2 + the corpus PDF).
// Each fixture carries the exact fields, the PDF text-layer lines, the
// reference config and the semantic decision per box. The test compares the
// decision (status, label, anchor observation, header/window evidence) and the
// numeric cost; a mismatch prints the first differences.
@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:feldexa_recognition/src/field_typing.dart';
import 'package:feldexa_recognition/src/graph_assignment.dart';
import 'package:flutter_test/flutter_test.dart';

class _Case {
  const _Case(this.name, this.expectedFields);

  final String name;
  final int expectedFields;
}

const List<_Case> _cases = <_Case>[_Case('t403', 337), _Case('corpus_b', 333)];

Map<String, Object?> _read(String name) {
  final File file = File('test/fixtures/graph_parity/$name');
  expect(file.existsSync(), isTrue, reason: 'missing fixture ${file.path}');
  return jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
}

GraphBox _box(Map<String, Object?> raw) => GraphBox(
  (raw['x']! as num).toDouble(),
  (raw['y']! as num).toDouble(),
  (raw['width']! as num).toDouble(),
  (raw['height']! as num).toDouble(),
);

void main() {
  test('feature flag defaults off', () {
    expect(graphAssignmentEnabled, isFalse);
    expect(const FieldTypingConfig().graphAssignment, isFalse);
    expect(
      const FieldTypingConfig(graphAssignment: true).graphAssignment,
      isTrue,
    );
  });

  for (final _Case testCase in _cases) {
    test(
      '${testCase.name}: Python graph parity on ${testCase.expectedFields} boxes',
      () {
        final Map<String, Object?> input = _read('${testCase.name}_input.json');
        final Map<String, Object?> expected = _read(
          '${testCase.name}_expected.json',
        );
        final List<Map<String, Object?>> fieldsJson =
            (input['fields']! as List<Object?>).cast<Map<String, Object?>>();
        final List<Map<String, Object?>> observationsJson =
            (input['observations']! as List<Object?>)
                .cast<Map<String, Object?>>();
        expect(fieldsJson.length, testCase.expectedFields);

        final List<GraphField> fields = <GraphField>[
          for (final Map<String, Object?> raw in fieldsJson)
            GraphField(
              id: raw['id']! as String,
              pageIndex: raw['pageIndex']! as int,
              fieldType: raw['fieldType']! as String,
              box: _box(raw['box']! as Map<String, Object?>),
            ),
        ];
        final List<GraphLine> observations = <GraphLine>[
          for (final Map<String, Object?> raw in observationsJson)
            GraphLine(
              id: raw['id']! as String,
              pageIndex: raw['pageIndex']! as int,
              text: raw['text']! as String,
              box: _box(raw['box']! as Map<String, Object?>),
              confidence: (raw['confidence']! as num).toDouble(),
              source: raw['source']! as String,
            ),
        ];

        final GraphAssignmentResult result =
            GraphAssignmentEngine.solveDocument(
              documentId: input['documentId']! as String,
              fields: fields,
              observations: observations,
            );
        final List<GraphAssignment> actual = <GraphAssignment>[
          for (final GraphPageResult page in result.pages) ...page.assignments,
        ];
        final Map<String, GraphAssignment> actualById =
            <String, GraphAssignment>{
              for (final GraphAssignment assignment in actual)
                assignment.fieldId: assignment,
            };
        final List<Map<String, Object?>> expectedAssignments =
            (expected['assignments']! as List<Object?>)
                .cast<Map<String, Object?>>();
        expect(actual.length, expectedAssignments.length);

        final List<String> mismatches = <String>[];
        for (final Map<String, Object?> wanted in expectedAssignments) {
          final String fieldId = wanted['fieldId']! as String;
          final GraphAssignment? got = actualById[fieldId];
          if (got == null) {
            mismatches.add('$fieldId: missing');
            continue;
          }
          void check(String key, Object? actualValue) {
            final Object? wantedValue = wanted[key];
            if (actualValue != wantedValue) {
              mismatches.add(
                '$fieldId.$key: got $actualValue want $wantedValue',
              );
            }
          }

          check('status', got.status);
          check('label', got.label);
          check('observationId', got.observationId);
          check('headerKind', got.evidence['headerKind']);
          check('headerDomain', got.evidence['headerDomain']);
          check('window', got.evidence['window']);
          check('blockId', got.evidence['blockId']);
          final Object? wantedCost = wanted['cost'];
          if (wantedCost == null) {
            check('cost', got.cost);
          } else if (got.cost == null ||
              ((got.cost! - (wantedCost as num).toDouble()).abs() > 1e-9)) {
            mismatches.add('$fieldId.cost: got ${got.cost} want $wantedCost');
          }
        }
        if (mismatches.isNotEmpty) {
          fail(
            '${mismatches.length} parity mismatches; first 25:\n${mismatches.take(25).join('\n')}',
          );
        }

        // Page structure and status counts are additional frozen evidence.
        final Map<String, Object?> counts =
            expected['semanticCounts']! as Map<String, Object?>;
        for (final String status in <String>[
          'assigned',
          'ambiguous',
          'unresolved',
        ]) {
          expect(
            actual
                .where((GraphAssignment item) => item.status == status)
                .length,
            counts[status],
            reason: '${testCase.name} $status count',
          );
        }
        final List<Map<String, Object?>> expectedPages =
            (expected['pages']! as List<Object?>).cast<Map<String, Object?>>();
        expect(result.pages.length, expectedPages.length);
        for (int i = 0; i < expectedPages.length; i++) {
          final Map<String, Object?> page = expectedPages[i];
          expect(result.pages[i].pageIndex, page['pageIndex']);
          expect(result.pages[i].observations, page['observations']);
          expect(result.pages[i].candidates, page['candidates']);
          expect(result.pages[i].sharedLabels, page['sharedLabels']);
        }
      },
    );
  }

  test('deterministic: two solves are byte-identical', () {
    final Map<String, Object?> input = _read('corpus_b_input.json');
    List<GraphField> fields() => <GraphField>[
      for (final Map<String, Object?> raw
          in (input['fields']! as List<Object?>).cast<Map<String, Object?>>())
        GraphField(
          id: raw['id']! as String,
          pageIndex: raw['pageIndex']! as int,
          fieldType: raw['fieldType']! as String,
          box: _box(raw['box']! as Map<String, Object?>),
        ),
    ];
    List<GraphLine> observations() => <GraphLine>[
      for (final Map<String, Object?> raw
          in (input['observations']! as List<Object?>)
              .cast<Map<String, Object?>>())
        GraphLine(
          id: raw['id']! as String,
          pageIndex: raw['pageIndex']! as int,
          text: raw['text']! as String,
          box: _box(raw['box']! as Map<String, Object?>),
          confidence: (raw['confidence']! as num).toDouble(),
          source: raw['source']! as String,
        ),
    ];
    String render() {
      final GraphAssignmentResult result = GraphAssignmentEngine.solveDocument(
        documentId: input['documentId']! as String,
        fields: fields(),
        observations: observations(),
      );
      return jsonEncode(<Object?>[
        for (final GraphPageResult page in result.pages)
          for (final GraphAssignment assignment in page.assignments)
            assignment.toMap(),
      ]);
    }

    expect(render(), render());
  });

  test('gated geometry header-fill matches the Python fill golden', () {
    final Map<String, Object?> golden = _read('geometry_fill_expected.json');
    final List<Map<String, Object?>> observationsJson =
        (golden['observations']! as List<Object?>).cast<Map<String, Object?>>();
    final List<GraphLine> observations = <GraphLine>[
      for (final Map<String, Object?> raw in observationsJson)
        GraphLine(
          id: raw['id']! as String,
          pageIndex: raw['pageIndex']! as int,
          text: raw['text']! as String,
          box: _box(raw['box']! as Map<String, Object?>),
          confidence: (raw['confidence']! as num).toDouble(),
          source: raw['source']! as String,
        ),
    ];
    final List<Map<String, Object?>> cellsJson =
        (golden['cells']! as List<Object?>).cast<Map<String, Object?>>();
    final List<GraphCell> cells = <GraphCell>[
      for (final Map<String, Object?> raw in cellsJson)
        GraphCell(box: _box(raw), measuredSides: raw['measuredSides']! as int),
    ];
    final Map<String, Object?> labels =
        golden['labels']! as Map<String, Object?>;
    final List<GraphAssignment> assignments = <GraphAssignment>[
      for (final MapEntry<String, Object?> entry in labels.entries)
        GraphAssignment(
          fieldId: entry.key,
          pageIndex: 0,
          fieldType: entry.key == 's3' ? 'checkbox' : 'text',
          box: entry.key == 's6'
              ? const GraphBox(400, 500, 100, 20)
              : const GraphBox(105, 205, 110, 20),
          status: entry.value == null ? 'unresolved' : 'assigned',
          label: entry.value as String?,
        ),
    ];
    final GraphGeometryFillResult result = GraphGeometryHeaderFill.fill(
      assignments: assignments,
      observations: observations,
      cellsByPage: <int, List<GraphCell>>{0: cells},
    );
    expect(result.applied, isTrue);
    final Map<String, Object?> actualLabels = <String, Object?>{
      for (final GraphAssignment assignment in result.assignments)
        assignment.fieldId: assignment.label,
    };
    expect(actualLabels, golden['filled']);

    // Without measured cells (no PDF vector layer) the pass is a no-op.
    final GraphGeometryFillResult noCells = GraphGeometryHeaderFill.fill(
      assignments: assignments,
      observations: observations,
      cellsByPage: const <int, List<GraphCell>>{},
    );
    expect(noCells.applied, isFalse);
    expect(
      noCells.assignments.map((GraphAssignment item) => item.label).toList(),
      assignments.map((GraphAssignment item) => item.label).toList(),
    );
  });

  test('real corpus geometry: 424 vector cells, 12 accepted / 9 rejected', () {
    final Map<String, Object?> input = _read('corpus_b_input.json');
    final Map<String, Object?> expected = _read('corpus_b_expected.json');
    final Map<String, Object?> geometry = _read(
      'geometry_corpus_b_expected.json',
    );
    final Map<String, Object?> sourceTypes =
        geometry['sourceTypeByField']! as Map<String, Object?>;
    final Map<String, Object?> boxes = <String, Object?>{
      for (final Map<String, Object?> raw
          in (input['fields']! as List<Object?>).cast<Map<String, Object?>>())
        raw['id']! as String: raw['box'],
    };
    final Map<String, Object?> graphById = <String, Object?>{
      for (final Map<String, Object?> raw
          in (expected['assignments']! as List<Object?>)
              .cast<Map<String, Object?>>())
        raw['fieldId']! as String: raw,
    };
    final Map<String, Object?> labelsBefore =
        geometry['labelsBefore']! as Map<String, Object?>;
    final List<GraphAssignment> assignments = <GraphAssignment>[
      for (final MapEntry<String, Object?> entry in graphById.entries)
        GraphAssignment(
          fieldId: entry.key,
          pageIndex:
              (entry.value! as Map<String, Object?>)['pageIndex']! as int,
          sourceType: sourceTypes[entry.key] as String?,
          fieldType:
              (entry.value! as Map<String, Object?>)['status'] == 'assigned'
              ? 'text'
              : 'text',
          box: _box(boxes[entry.key]! as Map<String, Object?>),
          status: (entry.value! as Map<String, Object?>)['status']! as String,
          label: labelsBefore[entry.key] as String?,
        ),
    ];
    final List<Map<String, Object?>> cellsJson =
        (geometry['cells']! as List<Object?>).cast<Map<String, Object?>>();
    expect(cellsJson, hasLength(424));
    final List<GraphCell> cells = <GraphCell>[
      for (final Map<String, Object?> raw in cellsJson)
        GraphCell(box: _box(raw), measuredSides: raw['sideCount']! as int),
    ];
    final List<Map<String, Object?>> observationsJson =
        (input['observations']! as List<Object?>).cast<Map<String, Object?>>();
    final List<GraphLine> observations = <GraphLine>[
      for (final Map<String, Object?> raw in observationsJson)
        GraphLine(
          id: raw['id']! as String,
          pageIndex: raw['pageIndex']! as int,
          text: raw['text']! as String,
          box: _box(raw['box']! as Map<String, Object?>),
          confidence: (raw['confidence']! as num).toDouble(),
          source: raw['source']! as String,
        ),
    ];
    final Map<int, List<GraphCell>> cellsByPage = <int, List<GraphCell>>{
      for (int page = 0; page < 8; page++)
        page: <GraphCell>[
          for (int i = 0; i < cellsJson.length; i++)
            if (cellsJson[i]['pageIndex'] == page) cells[i],
        ],
    };
    final GraphGeometryFillResult result = GraphGeometryHeaderFill.fill(
      assignments: assignments,
      observations: observations,
      cellsByPage: cellsByPage,
    );
    expect(result.applied, isTrue);
    final List<Object?> actualAccepted =
        result.changes
            .map((Map<String, Object?> item) => item['fieldId'])
            .toList()
          ..sort();
    final List<Object?> expectedAccepted = List<Object?>.of(
      (geometry['accepted']! as List<Object?>),
    )..sort();
    expect(actualAccepted, expectedAccepted);
    Map<String, Object?> rejectedEntry(Map<String, Object?> item) =>
        <String, Object?>{
          'fieldId': item['fieldId'],
          'label': item['label'],
          'reason': item['reason'],
        };
    int byFieldId(Map<String, Object?> a, Map<String, Object?> b) =>
        (a['fieldId']! as String).compareTo(b['fieldId']! as String);
    final List<Map<String, Object?>> actualRejected =
        result.rejected.map(rejectedEntry).toList()..sort(byFieldId);
    final List<Map<String, Object?>> expectedRejected =
        (geometry['rejected']! as List<Object?>)
            .cast<Map<String, Object?>>()
            .map(rejectedEntry)
            .toList()
          ..sort(byFieldId);
    expect(actualRejected, expectedRejected);
    final Map<String, Object?> actualLabels = <String, Object?>{
      for (final GraphAssignment assignment in result.assignments)
        assignment.fieldId: assignment.label,
    };
    final Map<String, Object?> expectedLabels =
        geometry['labelsAfter']! as Map<String, Object?>;
    for (final String fieldId in expectedLabels.keys) {
      expect(actualLabels[fieldId], expectedLabels[fieldId], reason: fieldId);
    }
  });
}
