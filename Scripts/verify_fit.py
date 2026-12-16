"""Verify Pacefolio's synthetic exports using Garmin's independent FIT decoder."""
import math
from pathlib import Path
import sys

from garmin_fit_sdk import Decoder, Stream


def read(path):
    decoder = Decoder(Stream.from_file(str(path)))
    assert decoder.is_fit(), path
    assert decoder.check_integrity(), path
    messages, errors = Decoder(Stream.from_file(str(path))).read()
    assert not errors, errors
    return messages


def verify(directory, reference=None):
    original = read(directory / "original.fit")
    edited = read(directory / "edited.fit")
    partial = read(directory / "partial.fit")
    target = 5149.90
    session = edited["session_mesgs"][0]
    assert math.isclose(session["total_distance"], target, abs_tol=0.00001)
    assert math.isclose(sum(m["total_distance"] for m in edited["lap_mesgs"]), target, abs_tol=0.00001)
    assert math.isclose(edited["record_mesgs"][-1]["distance"], target, abs_tol=0.00001)
    assert math.isclose(session["enhanced_avg_speed"], target / session["total_timer_time"], abs_tol=0.00051)
    assert "developer_data_id_mesgs" in original and "field_description_mesgs" in original
    assert all(m.get("developer_fields") for m in original["record_mesgs"])
    assert original.keys() == edited.keys()
    for key in original.keys() - {"session_mesgs", "lap_mesgs", "record_mesgs"}:
        assert original[key] == edited[key], key
    for key, ignored in (
        ("session_mesgs", {"total_distance", "avg_speed", "enhanced_avg_speed"}),
        ("lap_mesgs", {"total_distance", "avg_speed", "enhanced_avg_speed"}),
        ("record_mesgs", {"distance"}),
    ):
        for before, after in zip(original[key], edited[key], strict=True):
            assert {k: v for k, v in before.items() if k not in ignored} == {
                k: v for k, v in after.items() if k not in ignored
            }, key
    assert not any("heart_rate" in record for record in partial["record_mesgs"])
    print("Garmin SDK verified all three FIT files and the corrected 5,149.90 m total.")
    if (directory / "repaired.fit").exists():
        fixed = read(directory / "repaired.fit")
        assert fixed["session_mesgs"][0]["total_distance"] == target
        for i, (before, after) in enumerate(zip(edited["record_mesgs"], fixed["record_mesgs"], strict=True)):
            if i in (3, 6, 7, 8):
                assert {k:v for k,v in before.items() if k not in ("position_lat", "position_long")} == {
                    k:v for k,v in after.items() if k not in ("position_lat", "position_long")}
                if i == 3:
                    assert math.isclose(after["position_lat"] * 180 / 2**31, 37.804, abs_tol=1e-7)
                    assert math.isclose(after["position_long"] * 180 / 2**31, -122.4503, abs_tol=1e-7)
                else:
                    assert "position_lat" not in after and "position_long" not in after
            else:
                assert before == after
        private = read(directory / "filtered.fit")
        assert len(private["record_mesgs"]) == len(original["record_mesgs"])
        for record in private["record_mesgs"]:
            assert set(record).isdisjoint({"position_lat", "position_long", "heart_rate", "power", "cadence",
                                           "developer_fields", "altitude", "enhanced_altitude"})
        manual = read(directory / "summary.fit")
        assert not any(manual[k] for k in ("record_mesgs", "event_mesgs", "lap_mesgs"))
        assert manual["session_mesgs"][0]["total_distance"] == target
        assert manual["session_mesgs"][0]["total_elapsed_time"] == 1872
        print("Garmin SDK verified the map edit, filtered records and summary-only FIT.")
    if reference:
        source = read(reference)
        corrected = read(directory / "reference-edited.fit")
        assert corrected["session_mesgs"][0]["total_distance"] == target
        assert corrected["record_mesgs"][-1]["distance"] == target
        assert source.keys() == corrected.keys()
        for key in source.keys() - {"session_mesgs", "lap_mesgs", "record_mesgs"}:
            assert source[key] == corrected[key], key
        for before, after in zip(source["record_mesgs"], corrected["record_mesgs"], strict=True):
            assert {**before, "distance": after.get("distance")} == {**after, "distance": after.get("distance")}
        print("Garmin SDK verified preservation of the reference activity's auxiliary messages.")


if __name__ == "__main__":
    verify(Path(sys.argv[1]), Path(sys.argv[2]) if len(sys.argv) > 2 else None)
