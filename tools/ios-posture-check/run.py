"""Capture the same foreground reading task in every supported Duo pose and rotation."""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess

from PIL import Image, ImageStat


def command(*args):
    result = subprocess.run(list(map(str, args)), text=True, capture_output=True)
    if result.returncode:
        raise RuntimeError(result.stderr.strip() or result.stdout.strip())
    return result.stdout


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--agent-device", required=True, type=Path,
                        help="session-specific executable returned by T3 device_open")
    parser.add_argument("--bundle", required=True)
    parser.add_argument("--expect", required=True, help="visible screen label common to every pose")
    parser.add_argument("--output", required=True, type=Path, help="new evidence directory")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=False)
    device = args.agent_device
    command(device, "open", args.bundle, "--foreground")
    results = []
    for pose in ("closed", "half-open", "open"):
        hinge = json.loads(command(device, "fold", pose, "--json"))["data"]
        for orientation in ("portrait", "landscape-left", "landscape-right"):
            case = args.output / f"{pose}-{orientation}"
            case.mkdir()
            rotation = json.loads(command(device, "orientation", orientation, "--json"))["data"]
            snapshot = command(device, "snapshot", "-i")
            (case / "accessibility.txt").write_text(snapshot, encoding="utf-8")
            shot = case / "screen.png"
            command(device, "screenshot", shot)
            with Image.open(shot) as im:
                size = im.size
                contrast = ImageStat.Stat(im.convert("L")).stddev[0]
            row = dict(pose=pose, orientation=orientation, hinge=hinge, rotation=rotation,
                       image_size=size, image_sha256=hashlib.sha256(shot.read_bytes()).hexdigest(),
                       visible_label=args.expect in snapshot, foreground=f"App: {args.bundle}" in snapshot,
                       nonblank=contrast > 1)
            results.append(row)
            (args.output / "results.json").write_text(json.dumps(results, indent=2), encoding="utf-8")
            print(pose, orientation, size, row["visible_label"], flush=True)
    if not all(r["foreground"] and r["visible_label"] and r["nonblank"] for r in results):
        raise SystemExit("One or more poses lost the expected screen. Inspect the per-pose captures.")


if __name__ == "__main__":
    main()
