"""
Checks that the DAX user-defined-function files are what tools/dax_udf/build_udf.py
generates from the calculated-table files (date/dax/DateTable.dax and
time/dax/TimeTable.dax), so a fix to one version cannot miss the other.

Pure Python: runs everywhere, including CI. If it fails, run

    python tools/dax_udf/build_udf.py
"""
from __future__ import annotations

import pathlib
import sys

import pytest

_ROOT = pathlib.Path(__file__).resolve().parents[2]
sys.path.insert(0, str(_ROOT / "tools" / "dax_udf"))
import build_udf  # noqa: E402

_GENERATED = build_udf.build()


@pytest.mark.parametrize("path", sorted(_GENERATED))
def test_function_file_matches_its_calculated_table(path):
    committed = (_ROOT / path).read_bytes().decode("utf-8").replace("\r\n", "\n")
    assert committed == _GENERATED[path], (
        f"{path} is out of date with its calculated-table source: run python tools/dax_udf/build_udf.py")
