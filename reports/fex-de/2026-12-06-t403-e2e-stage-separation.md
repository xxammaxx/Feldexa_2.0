# T403 E2E stage separation and completion fix (2026-12-06)

Branch `fex-de-textmissing`. No product runtime, scorer or GT change; the test
driver and lab bridge only.

## Findings

1. **Wrapper masked the exit code.** The run command ended with
   `... ; echo EXIT=$?`, so a failed driver appeared as exit 0. The driver
   itself already returned 1. The wrapper must not append an echo after the
   driver.
2. **Label gate skipped independent checks.** `SCORING_EXIT:1` exited before
   artifact, placement, export-value and static checks. The driver now records
   the label gate as FAIL, continues all independent checks, and exits 1 at the
   end.
3. **Export value check false-failed.** `pdftotext ... | grep -Fq` under
   `set -o pipefail` returns SIGPIPE (141) when grep exits early, even when the
   value is present. The full text is now read once and matched with a
   here-string.
4. **Delayed completion for hours.** The Gradle daemon stayed a child of the
   compute-slot wrapper and held the heavy/emulator lock after the test had
   finished. Stopping the daemon at ~18:32 released a wrapper that had reported
   `driver.log` completion but not its process exit. The driver cleanup now runs
   `gradlew --stop`.
5. **Static gate exposed lab-bridge infos.** The newly reached
   `flutter analyze` failed on three pre-existing info-level
   `depend_on_referenced_packages` findings in the lab-only mask bridge. The
   bridge now carries `ignore_for_file: depend_on_referenced_packages`;
   `flutter analyze --no-pub` is clean (exit 0, 7.2 s warm).

## Stage evidence (run-20261206-textmissing-product-stages2)

| Stage | Record |
|---|---|
| Test execution | `TEST_EXIT:0`, `MARKERS_COMPLETE` |
| Scoring | `SCORING_EXIT:1`, `LABEL_GATE:FAIL` |
| Export artifact | 8 pages, no AcroForm, sha256 recorded |
| Placement | `PLACEMENT_EXIT:0`, `PLACEMENT:PROVEN` |
| Export values | `VALUE_PRESENT` x3, `EXPORT_VALUES:PASS` |
| Static gates | `STATIC_GATES:analyze=0:format=0` |
| Overall | `RESULT:FAIL_LABEL_GATE`; driver exits 1 because the unchanged 90 % label gate is missed at 82.96 % |

The same analysis content is produced (323 suggestions, 311 labeled); the
failing stage is only the pre-existing label-accuracy gate.

## Files

- `tools/android/t403_drive_wohngeld_qualification.sh`
- `tools/research/info_loss/bridge/mask_bridge.dart`

No NOT_RUN is hidden: the final combined driver rerun after the analyze fix is
marked NOT_RUN; the direct analyze command is the evidence.


## Final combined run (replaces the previous NOT_RUN)

Run `run-20261206-textmissing-ocrwords` (and the later captionfix run) executed
every stage on the final product state:

```
TEST_EXIT:0  MARKERS_COMPLETE
SCORING_EXIT:1  LABEL_GATE:FAIL
ARTIFACT:8 pages, no AcroForm, sha256 recorded
PLACEMENT_EXIT:0  PLACEMENT:PROVEN
VALUE_PRESENT x3  EXPORT_VALUES:PASS
STATIC_GATES:analyze=0:format=0
PRIVACY_LOG_CHECK:PASS  PRIVACY_SOURCE_CHECK:PASS
RESULT:FAIL_LABEL_GATE
compute_slot SETTLED exit_code=1 adopted_failures=[]
```

The Gradle daemon no longer holds the slot: the compute slot settled
immediately with no adopted failures. The wrapper exit code is 1, matching the
driver.
