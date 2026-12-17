#!/usr/bin/env python3
"""Regenerate ``Conformance/fixtures/omp/sample-1.2/`` — ``sample-1.2.mem`` as an Open Memory
Protocol (editors' draft v0.6.1) export in the bundle form.

    python3 Conformance/fixtures/generate_omp_sample.py

The output is deterministic: ``exported_at`` is the bundle's own ``createdAt``, the memories
keep the bundle's order (kinds in import order; the sample has no tombstones), and every record
is canonical JSON. The ``origin`` is the one derived from the bundle's generator. Both
reference SDKs must produce these exact bytes from ``sample-1.2.mem`` and must read the
directory back into a bundle whose ``items/`` streams and ``CHECKSUMS`` are byte-identical to
``sample-1.2.mem``. Copy the regenerated directory to
the sibling repository so the fixtures stay identical.
"""
from __future__ import annotations

import shutil
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parents[1]))

from portable_memory.adapters.omp import OMPAdapter  # noqa: E402


def main() -> None:
    out = HERE / "omp" / "sample-1.2"
    if out.exists():
        shutil.rmtree(out)
    out.parent.mkdir(parents=True, exist_ok=True)
    rep = OMPAdapter.to_omp(HERE / "sample-1.2.mem", out)
    print(f"wrote {out.relative_to(HERE)}: {rep.memories} memories, origin {rep.origin}")


if __name__ == "__main__":
    main()
