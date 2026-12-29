"""Aggregate one JSONL per configuration. Times are in milliseconds."""
import json
import math
import statistics
import sys
from pathlib import Path


def distribution(rows, name):
    samples = sorted(x for row in rows for x in row[name])
    return {"n": len(samples), **{f"p{p}": round(samples[math.ceil(p * len(samples) / 100) - 1], 3)
                                for p in (50, 95, 99)}}


def aggregate(path):
    rows = [json.loads(line) for line in path.read_text().splitlines() if line]
    if not rows or any(not row["exact"] or row["bulkBytes"] != 524296 for row in rows):
        raise ValueError(f"empty or corrupted sample set in {path}")
    settings = ("mode", "delay", "jitter", "loss", "mbps", "binary")
    if any(any(row[k] != rows[0][k] for k in settings) or
           ("wireguard" in row) != ("wireguard" in rows[0]) for row in rows):
        raise ValueError(f"mixed configurations in {path}")
    result = {"file": path.name, "runs": len(rows), "keys": distribution(rows, "keys"),
              "underLoad": distribution(rows, "loaded"), "stalls": sum(row["stalls"] for row in rows)}
    for row in rows:
        prefix = "ws" if row["mode"] == "direct" else "client"
        for phase in ("chat", "screen", "bulk", "connected"):
            row[phase + "Down"] = row["wire"][phase].get(prefix + "_down", 0)
        row["bulkMiBps"] = row["bulkBytes"] * 1000 / (2**20 * row["bulkMs"])
        if "wireguard" in row:
            start, end = (row["wireguard"][k] for k in ("keyStart", "keyEnd"))
            row["wgPhoneBytesPerKey"] = (end["phoneBytes"] - start["phoneBytes"]) / len(row["keys"])
    for name in ("cold", "dropMs", "dropEcho", "terminal", "chat", "keyBytes", "bulkMs", "bulkMiBps",
                 "connectedDown", "screenDown", "chatDown", "bulkDown", "wgPhoneBytesPerKey", "stallInputMs",
                 "rebootMs", "restartMs", "wakeMs", "directUpMs", "directDownMs", "roamMs", "roamEcho"):
        if name in rows[0]:
            result[name] = round(statistics.median(row[name] for row in rows), 3)
    return result


if __name__ == "__main__":
    if len(sys.argv) < 2:
        sys.exit("usage: summarize.py result.jsonl [...]")
    for file in sys.argv[1:]:
        print(json.dumps(aggregate(Path(file))))
