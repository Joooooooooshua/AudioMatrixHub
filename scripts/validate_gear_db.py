#!/usr/bin/env python3
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DACS_PATH = ROOT / "gear-db" / "dacs_db.json"
HPS_PATH = ROOT / "gear-db" / "headphones_db.json"


def fail(msg: str) -> None:
    print(f"VALIDATION ERROR: {msg}", file=sys.stderr)
    sys.exit(1)


def main() -> None:
    dacs_doc = json.loads(DACS_PATH.read_text(encoding="utf-8"))
    hps_doc = json.loads(HPS_PATH.read_text(encoding="utf-8"))

    if dacs_doc.get("schemaVersion") != 1:
        fail("dacs_db.json schemaVersion must be 1")
    if hps_doc.get("schemaVersion") != 1:
        fail("headphones_db.json schemaVersion must be 1")

    dacs = dacs_doc.get("dacs", [])
    hps = hps_doc.get("headphones", [])

    if len(dacs) < 30:
        fail(f"Expected >= 30 DAC entries, got {len(dacs)}")
    if len(hps) < 200:
        fail(f"Expected >= 200 Headphone entries, got {len(hps)}")

    dac_ids = set()
    for d in dacs:
        did = d.get("id")
        if not did or did in dac_ids:
            fail(f"Duplicate or empty DAC id: {did}")
        dac_ids.add(did)
        if not d.get("brand") or not d.get("name"):
            fail(f"DAC {did} missing brand/name")
        if float(d.get("vMax", 0)) <= 0 or float(d.get("zOut", -1)) < 0:
            fail(f"DAC {did} invalid vMax/zOut")
        for tier in d.get("impedanceVoltageTiers") or []:
            if tier["maxOhms"] < tier["minOhms"] or tier["vMax"] <= 0:
                fail(f"DAC {did} invalid impedanceVoltageTier")

    hp_ids = set()
    valid_types = {"open-back", "closed-back", "iem", "on-ear"}
    valid_units = {"dB/Vrms", "dB/mW"}
    for h in hps:
        hid = h.get("id")
        if not hid or hid in hp_ids:
            fail(f"Duplicate or empty Headphone id: {hid}")
        hp_ids.add(hid)
        if not h.get("brand") or not h.get("name"):
            fail(f"Headphone {hid} missing brand/name")
        if h.get("type") not in valid_types:
            fail(f"Headphone {hid} invalid type: {h.get('type')}")
        if float(h.get("impedance", 0)) < 1.0:
            fail(f"Headphone {hid} invalid impedance")
        if h.get("sensitivityUnit") not in valid_units:
            fail(f"Headphone {hid} invalid sensitivityUnit: {h.get('sensitivityUnit')}")
        sens = float(h.get("sensitivityValue", 0))
        if sens < 60.0 or sens > 150.0:
            fail(f"Headphone {hid} unreasonable sensitivityValue: {sens}")

    print(f"OK: {len(dacs)} DAC profiles and {len(hps)} Headphone profiles validated.")


if __name__ == "__main__":
    main()
