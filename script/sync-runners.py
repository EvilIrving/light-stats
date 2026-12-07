#!/usr/bin/env python3

from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Any

from PIL import Image

REPO_ROOT = Path(__file__).resolve().parent.parent
OUTPUT_DIR = REPO_ROOT / "Light Stats" / "Resources" / "Runners"

RUNCAT_NEO_REPO = "https://github.com/runcat-dev/RunCatNeo.git"
RUNNER_GALLERY_REPO = "https://github.com/runcat-dev/RunnerGallery.git"

REQUIRED_LOCALES = ("en", "zh-Hans", "ja", "ko")

# Matches RunCatNeo's RunnerKind.swift + FrameOrder.swift.
RUNCAT_NEO_SPECS: list[dict[str, Any]] = [
    {
        "id": "cat",
        "xcstrings_key": "cat",
        "folder": "Cat",
        "frame_order": "ascending",
        "tags": ["animal"],
    },
    {
        "id": "dog",
        "xcstrings_key": "dog",
        "folder": "Dog",
        "frame_order": "ascending",
        "tags": ["animal", "dog"],
    },
    {
        "id": "slime",
        "xcstrings_key": "slime",
        "folder": "Slime",
        "frame_order": "partyHorn",
        "tags": ["object"],
    },
    {
        "id": "drop",
        "xcstrings_key": "drop",
        "folder": "Drop",
        "frame_order": "ascending",
        "tags": ["object"],
    },
    {
        "id": "coffee",
        "xcstrings_key": "coffee",
        "folder": "Coffee",
        "frame_order": "ascending",
        "tags": ["object"],
    },
    {
        "id": "newton-cradle",
        "xcstrings_key": "newtonCradle",
        "folder": "Newton's Cradle",
        "frame_order": "pendulum",
        "tags": ["mechanism"],
    },
    {
        "id": "engine",
        "xcstrings_key": "engine",
        "folder": "Engine",
        "frame_order": "ascending",
        "tags": ["mechanism"],
    },
    {
        "id": "mochi",
        "xcstrings_key": "mochi",
        "folder": "Mochi",
        "frame_order": "swing",
        "tags": ["object"],
    },
]

FRAME_INDEX_RE = re.compile(r"frame-(\d+)\.png$", re.IGNORECASE)
SAFE_ID_RE = re.compile(r"^[a-z0-9][a-z0-9-]*$")


def run_git(args: list[str], cwd: Path | None = None) -> str:
    result = subprocess.run(
        ["git", *args],
        cwd=str(cwd) if cwd else None,
        check=True,
        capture_output=True,
        text=True,
    )
    return result.stdout.strip()


def shallow_clone(url: str, dest: Path, ref: str | None) -> str:
    cmd = ["clone", "--depth", "1"]
    if ref:
        cmd.extend(["--branch", ref])
    cmd.extend([url, str(dest)])
    run_git(cmd)
    return run_git(["rev-parse", "HEAD"], cwd=dest)


def sorted_frame_paths(paths: list[Path], runner_id: str) -> list[Path]:
    indexed: list[tuple[int, Path]] = []
    for path in paths:
        match = FRAME_INDEX_RE.search(path.name)
        if not match:
            continue
        indexed.append((int(match.group(1)), path))
    if not indexed:
        raise ValueError(f"Runner '{runner_id}' has no frame PNGs")
    indexed.sort(key=lambda item: item[0])
    indices = [idx for idx, _ in indexed]
    expected = list(range(len(indexed)))
    if indices != expected:
        raise ValueError(
            f"Runner '{runner_id}' has non-contiguous frame indices {indices}, expected {expected}"
        )
    return [path for _, path in indexed]


def pack_sprite_strip(frame_paths: list[Path], output_png: Path) -> tuple[int, int]:
    frames: list[Image.Image] = []
    for path in frame_paths:
        with Image.open(path) as img:
            frames.append(img.convert("RGBA"))

    cell_width = max(img.width for img in frames)
    cell_height = max(img.height for img in frames)
    if cell_width <= 0 or cell_height <= 0:
        raise ValueError(f"Invalid frame dimensions {cell_width}x{cell_height} for {output_png.name}")

    strip = Image.new("RGBA", (cell_width * len(frames), cell_height), (0, 0, 0, 0))
    for index, frame in enumerate(frames):
        offset_x = index * cell_width + (cell_width - frame.width) // 2
        offset_y = (cell_height - frame.height) // 2
        strip.paste(frame, (offset_x, offset_y))

    output_png.parent.mkdir(parents=True, exist_ok=True)
    strip.save(output_png, format="PNG", optimize=True)

    with Image.open(output_png) as verified:
        expected_size = (cell_width * len(frames), cell_height)
        if verified.size != expected_size:
            raise ValueError(
                f"Strip verification failed for {output_png.name}: got {verified.size}, expected {expected_size}"
            )
    return cell_width, cell_height


def load_runcat_neo_names(neo_root: Path) -> dict[str, dict[str, str]]:
    matches = list(neo_root.rglob("RunnerNames.xcstrings"))
    if not matches:
        raise FileNotFoundError("RunnerNames.xcstrings not found in RunCatNeo")
    data = json.loads(matches[0].read_text(encoding="utf-8"))
    strings = data.get("strings", {})
    names: dict[str, dict[str, str]] = {}
    for key, payload in strings.items():
        localizations = payload.get("localizations", {})
        entry: dict[str, str] = {}
        for locale in REQUIRED_LOCALES:
            value = localizations.get(locale, {}).get("stringUnit", {}).get("value")
            if value:
                entry[locale] = value.strip()
        names[key] = entry
    return names


def extract_locales(raw_names: dict[str, Any], runner_id: str) -> dict[str, str]:
    result: dict[str, str] = {}
    for locale in REQUIRED_LOCALES:
        value = raw_names.get(locale)
        if not isinstance(value, str) or not value.strip():
            raise ValueError(f"Runner '{runner_id}' missing required locale '{locale}'")
        result[locale] = value.strip()
    return result


def collect_runcat_neo(neo_root: Path, staging_dir: Path) -> list[dict[str, Any]]:
    names_by_key = load_runcat_neo_names(neo_root)
    runners_root = (
        neo_root
        / "LocalPackage"
        / "Sources"
        / "UserInterface"
        / "Resources"
        / "Media.xcassets"
        / "Runners"
    )
    if not runners_root.is_dir():
        raise FileNotFoundError(f"Missing RunCatNeo runners directory: {runners_root}")

    entries: list[dict[str, Any]] = []
    for spec in RUNCAT_NEO_SPECS:
        runner_id = spec["id"]
        folder = runners_root / spec["folder"]
        if not folder.is_dir():
            raise FileNotFoundError(f"Missing RunCatNeo folder for '{runner_id}': {folder}")
        frame_paths = sorted_frame_paths(list(folder.rglob("*.png")), runner_id)
        resource_name = f"runner_{runner_id}"
        cell_w, cell_h = pack_sprite_strip(frame_paths, staging_dir / f"{resource_name}.png")
        localized_names = extract_locales(names_by_key.get(spec["xcstrings_key"], {}), runner_id)
        entries.append(
            {
                "id": runner_id,
                "resourceName": resource_name,
                "author": "Kyome22",
                "displayName": localized_names,
                "isTemplate": True,
                "tags": spec["tags"],
                "frameCount": len(frame_paths),
                "frameOrder": spec["frame_order"],
                "framePixelWidth": cell_w,
                "framePixelHeight": cell_h,
                "source": "RunCatNeo",
            }
        )
    return entries


def collect_runner_gallery(
    gallery_root: Path, staging_dir: Path, existing_ids: set[str]
) -> list[dict[str, Any]]:
    runners_dir = gallery_root / "runners"
    if not runners_dir.is_dir():
        raise FileNotFoundError(f"Missing RunnerGallery runners directory: {runners_dir}")

    entries: list[dict[str, Any]] = []
    for runner_dir in sorted(p for p in runners_dir.iterdir() if p.is_dir()):
        runner_id = runner_dir.name
        if not SAFE_ID_RE.match(runner_id):
            raise ValueError(f"Unexpected runner id '{runner_id}'")
        if runner_id in existing_ids:
            raise ValueError(f"Duplicate runner id '{runner_id}' across RunCatNeo and RunnerGallery")

        meta_path = runner_dir / "metadata.json"
        meta = json.loads(meta_path.read_text(encoding="utf-8"))
        runner_type = meta.get("type")
        if runner_type not in ("monochrome", "color"):
            raise ValueError(f"Runner '{runner_id}' has unsupported type '{runner_type}'")

        frames_dir = runner_dir / "frames"
        frame_paths = sorted_frame_paths(list(frames_dir.glob("*.png")), runner_id)
        resource_name = f"runner_{runner_id}"
        cell_w, cell_h = pack_sprite_strip(frame_paths, staging_dir / f"{resource_name}.png")

        author = str(meta.get("author", "")).strip() or "Unknown"
        tags = [str(tag).strip() for tag in meta.get("tags", []) if str(tag).strip()]
        localized_names = extract_locales(meta.get("displayName", {}), runner_id)

        entries.append(
            {
                "id": runner_id,
                "resourceName": resource_name,
                "author": author,
                "displayName": localized_names,
                "isTemplate": runner_type == "monochrome",
                "tags": tags,
                "frameCount": len(frame_paths),
                "frameOrder": "ascending",
                "framePixelWidth": cell_w,
                "framePixelHeight": cell_h,
                "source": "RunnerGallery",
            }
        )
    return entries


def build_attribution_text(
    neo_sha: str, gallery_sha: str, runners: list[dict[str, Any]]
) -> str:
    authors = sorted({entry["author"] for entry in runners})
    author_lines = "\n".join(f"  - {author}" for author in authors)
    return f"""Status Bar Runner Assets — Open-Source Attribution

The built-in status bar runner sprites and animation playback sequences are derived
from the following Apache-2.0 licensed open-source repositories:

  1. RunCatNeo (8 built-in monochrome runners)
     Repository: https://github.com/runcat-dev/RunCatNeo
     Commit:     {neo_sha}
     Copyright:  Takuto Nakamura (Kyome22)

  2. RunnerGallery (53 community runners)
     Repository: https://github.com/runcat-dev/RunnerGallery
     Commit:     {gallery_sha}
     Copyright:  Takuto Nakamura (Kyome22) and RunnerGallery contributors

License: Apache License, Version 2.0
You may obtain a copy of the License at:
  http://www.apache.org/licenses/LICENSE-2.0

Light Stats is an independent project and is not affiliated with or endorsed by RunCat.

Contributors ({len(authors)}):
{author_lines}
"""


def write_output(
    staging_dir: Path,
    catalog: dict[str, Any],
    attribution_text: str,
    output_dir: Path,
) -> None:
    output_dir.mkdir(parents=True, exist_ok=True)
    for old_file in output_dir.glob("runner_*.png"):
        old_file.unlink()
    for png in sorted(staging_dir.glob("runner_*.png")):
        (output_dir / png.name).write_bytes(png.read_bytes())

    catalog_path = output_dir / "runner_catalog.json"
    catalog_path.write_text(
        json.dumps(catalog, ensure_ascii=False, indent=2) + "\n",
        encoding="utf-8",
    )
    (output_dir / "ATTRIBUTION-Runners.txt").write_text(attribution_text, encoding="utf-8")


def main() -> int:
    parser = argparse.ArgumentParser(description="Sync status bar runners into Light Stats")
    parser.add_argument("--neo-ref", default=None, help="Optional branch/tag for RunCatNeo")
    parser.add_argument("--gallery-ref", default=None, help="Optional branch/tag for RunnerGallery")
    parser.add_argument("--output", type=Path, default=OUTPUT_DIR, help="Target resources folder")
    args = parser.parse_args()

    with tempfile.TemporaryDirectory(prefix="light-stats-runners-") as tmp:
        tmp_path = Path(tmp)
        neo_dir = tmp_path / "RunCatNeo"
        gallery_dir = tmp_path / "RunnerGallery"
        staging_dir = tmp_path / "staging"
        staging_dir.mkdir()

        print("Cloning RunCatNeo...")
        neo_sha = shallow_clone(RUNCAT_NEO_REPO, neo_dir, args.neo_ref)
        print(f"  RunCatNeo @ {neo_sha[:12]}")

        print("Cloning RunnerGallery...")
        gallery_sha = shallow_clone(RUNNER_GALLERY_REPO, gallery_dir, args.gallery_ref)
        print(f"  RunnerGallery @ {gallery_sha[:12]}")

        neo_entries = collect_runcat_neo(neo_dir, staging_dir)
        gallery_entries = collect_runner_gallery(
            gallery_dir, staging_dir, {item["id"] for item in neo_entries}
        )
        all_runners = neo_entries + gallery_entries

        catalog = {
            "schemaVersion": 1,
            "sources": {
                "RunCatNeo": {"repo": RUNCAT_NEO_REPO, "commit": neo_sha},
                "RunnerGallery": {"repo": RUNNER_GALLERY_REPO, "commit": gallery_sha},
            },
            "runners": all_runners,
        }
        attribution = build_attribution_text(neo_sha, gallery_sha, all_runners)
        write_output(staging_dir, catalog, attribution, args.output)

        total_bytes = sum(p.stat().st_size for p in args.output.glob("runner_*.png"))
        monochrome_count = sum(1 for r in all_runners if r["isTemplate"])
        color_count = len(all_runners) - monochrome_count
        print(
            f"Synced {len(all_runners)} runners "
            f"({monochrome_count} monochrome, {color_count} color), "
            f"total PNG size {total_bytes / 1024:.1f} KB -> {args.output}"
        )
    return 0


if __name__ == "__main__":
    sys.exit(main())
