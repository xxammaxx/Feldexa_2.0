#!/usr/bin/env python3
"""Contract tests binding the corpus driver and the integration test.

Run:
  python3 -m unittest tools/corpus/fex-de/test_driver_contract.py

These guard the P2-2 fix: the driver stages into a directory it passes to the
test explicitly (``--dart-define=FEX_CORPUS_DEVICE_DIR``), the staged manifest
must advertise the same directory, and unsafe ``--device-dir`` values are
rejected before any ``rm -rf`` can run.
"""

from __future__ import annotations

import subprocess
import unittest
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parent
REPO_ROOT = SCRIPT_DIR.parents[2]
DRIVER = REPO_ROOT / "tools" / "android" / "fex_corpus_drive.sh"
TEST_FILE = (
    REPO_ROOT
    / "apps"
    / "feldexa_app"
    / "integration_test"
    / "android_corpus_recognition_test.dart"
)


class DriverDeviceDirTests(unittest.TestCase):
    def test_unsafe_device_dir_is_rejected_before_any_work(self) -> None:
        for device_dir in (
            "/data/local/tmp/../sdcard/fex",
            "/data/local/tmp/../../sdcard/fex",
            "/data//local/tmp/fex",
            "data/local/tmp/fex",
            "/",
        ):
            with self.subTest(device_dir=device_dir):
                completed = subprocess.run(
                    [str(DRIVER), "--device-dir", device_dir, "--plan"],
                    capture_output=True,
                    text=True,
                    timeout=60,
                )
                self.assertEqual(completed.returncode, 1)
                self.assertIn(
                    "unsafe device staging directory",
                    completed.stdout + completed.stderr,
                )

    def test_driver_passes_the_staging_dir_to_the_test(self) -> None:
        text = DRIVER.read_text(encoding="utf-8")
        self.assertIn(
            '"--dart-define=FEX_CORPUS_DEVICE_DIR=$device_dir"', text
        )
        self.assertIn(
            '"--dart-define=FEX_DE_RECALL_RECONSTRUCTION=$recall"', text
        )
        expected_record = (
            'record_exit "$TEST_EXIT" "flutter test --no-pub $TEST_FILE '
            '-d $SERIAL --dart-define=FEX_CORPUS_DEVICE_DIR=$STAGING'
            '$RECORDED_RECALL_DEFINE"'
        )
        self.assertIn(expected_record, text)
        self.assertIn('RECORDED_RECALL_DEFINE=""', text)
        self.assertIn(
            '[[ -n "$RECALL_RECONSTRUCTION" ]] && '
            'RECORDED_RECALL_DEFINE=" '
            '--dart-define=FEX_DE_RECALL_RECONSTRUCTION='
            '$RECALL_RECONSTRUCTION"',
            text,
        )

    def test_driver_passes_the_optional_recall_flag(self) -> None:
        text = DRIVER.read_text(encoding="utf-8")
        self.assertIn('RECALL_RECONSTRUCTION="${FEX_DE_RECALL_RECONSTRUCTION:-}"', text)
        self.assertIn(
            'record "RECALL_RECONSTRUCTION:${RECALL_RECONSTRUCTION:-default-on}"',
            text,
        )
        self.assertIn(
            '"FEX_DE_RECALL_RECONSTRUCTION": env["RECALL_RECONSTRUCTION"]',
            text,
        )
        # Both evidence writers record the resolved effective value: an empty
        # flag means the production default ON, not an explicit 0.
        self.assertIn(
            '"FEX_DE_RECALL_RECONSTRUCTION": env.get("RECALL_RECONSTRUCTION", "")'
            '\n        or "default-on",',
            text,
        )
        self.assertIn(
            '"FEX_DE_RECALL_RECONSTRUCTION": env["RECALL_RECONSTRUCTION"]'
            '\n            or "default-on",',
            text,
        )
        self.assertNotIn(
            'FEX_DE_RECALL_RECONSTRUCTION"]\n            or "0"', text
        )
        self.assertNotIn('RECALL_RECONSTRUCTION", "")\n        or "0"', text)

    def test_driver_starts_adb_before_opening_the_lock(self) -> None:
        text = DRIVER.read_text(encoding="utf-8")
        start_server = text.find('"$ADB" start-server')
        lock_open = text.find('exec 9>"$LOCK_FILE"')
        self.assertGreaterEqual(start_server, 0)
        self.assertGreaterEqual(lock_open, 0)
        self.assertLess(start_server, lock_open)
        self.assertIn("exec 9>&-", text)

    def test_driver_cross_checks_the_staged_manifest_directory(self) -> None:
        text = DRIVER.read_text(encoding="utf-8")
        self.assertIn('STAGED_DEVICE_DIR="${STAGED_DEVICE_ROWS[0]-}"', text)
        self.assertIn(
            "staged manifest deviceDirectory '$STAGED_DEVICE_DIR' != '$STAGING'",
            text,
        )

    def test_driver_clears_default_staging_before_pushing(self) -> None:
        text = DRIVER.read_text(encoding="utf-8")
        self.assertIn('STALE_DIRS+=("$DEFAULT_STAGING")', text)
        clear_index = text.find('for stale_dir in "${STALE_DIRS[@]}"')
        push_index = text.find('push "$host_file" "$STAGING/$form_id.pdf"')
        self.assertGreaterEqual(clear_index, 0)
        self.assertGreater(push_index, clear_index)


class IntegrationTestDeviceDirTests(unittest.TestCase):
    def test_test_reads_the_device_dir_from_the_environment(self) -> None:
        text = TEST_FILE.read_text(encoding="utf-8")
        self.assertIn("String.fromEnvironment(", text)
        self.assertIn("'FEX_CORPUS_DEVICE_DIR'", text)

    def test_test_requires_the_manifest_to_match(self) -> None:
        text = TEST_FILE.read_text(encoding="utf-8")
        self.assertIn(
            "deviceDirectory $deviceDirectory does not match", text
        )


if __name__ == "__main__":
    unittest.main()
