#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Build whole production queue sections against a tiny native QMK harness.

Section markers intentionally fail closed if the keymap is reorganized. The
QMK build separately checks the complete translation unit and real headers.
"""
from pathlib import Path
import subprocess
import sys

root = Path(__file__).resolve().parents[1]
build = Path(sys.argv[1])
source = (root / 'keymap/nuphybar_enhanced.c').read_text()

def section(start, end):
    return source[source.index(start):source.index(end, source.index(start))]

(build / 'ble_input_under_test.inc').write_text('\n'.join([
    section('#ifndef NUPHYBAR_DIAGNOSTICS_ENABLE', 'extern DEV_INFO_STRUCT'),
    section('static nuphybar_state_t nuphybar_state;', 'static void render_enhancement(void);'),
    section('#if NUPHYBAR_DIAGNOSTICS_ENABLE\nstatic void clear_diagnostic_receipt_state', 'static void ensure_initialized(void) {'),
    section('bool pre_process_record_user(', 'bool process_record_user('),
]))
for diagnostics in (0, 1):
    binary = build / f'test_ble_input_{diagnostics}'
    subprocess.run([
        'cc', '-std=c11', '-Wall', '-Wextra', '-Werror',
        '-Wno-unused-function', '-Wno-unused-variable',
        f'-DNUPHYBAR_DIAGNOSTICS_ENABLE={diagnostics}',
        '-I', str(root / 'src'), '-I', str(build),
        *[str(p) for p in sorted((root / 'src').glob('*.c'))],
        str(root / 'tests/test_ble_input.c'), '-o', str(binary),
    ], check=True)
    subprocess.run([str(binary)], check=True)
