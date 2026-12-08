#!/usr/bin/env python3
# omarchy:summary=Print which catalog coding models fit this machine as JSON
# omarchy:hidden=true
"""Summarise Omarchy's local model catalog for this machine.

`omarchy-models` (the local-models service of Omarchy 4.6+) keeps the
catalog as this machine sees it in ``list.json`` and the hardware it measured
in ``status.json`` under ``~/.local/state/omarchy/agent-local/``. This helper
reads both read-only and under a size cap, keeps the coding (text) models,
folds a model's several runtimes into one line, and prints one JSON object
the panel can draw without parsing the catalog itself.

The engine decides what fits; nothing here guesses from model names or sizes.
"""

from __future__ import annotations

import json
import os
import sys
from pathlib import Path
from typing import Any

MAX_CATALOG_BYTES = 1_048_576
MAX_STATUS_BYTES = 262_144
MAX_MODELS = 64
MAX_TEXT_CHARS = 160


def state_dir() -> Path:
    home = os.environ.get("HOME") or str(Path.home())
    return Path(home) / ".local" / "state" / "omarchy" / "agent-local"


def read_text_capped(path: Path, limit: int) -> str:
    """Read at most ``limit`` bytes without following a symlink.

    The size is judged on what was actually read, so a file that grows after
    any earlier check still cannot be loaded beyond ``limit + 1`` bytes."""
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_CLOEXEC)
    with os.fdopen(fd, "rb") as handle:
        data = handle.read(limit + 1)
    if len(data) > limit:
        raise ValueError(f"{path.name} is larger than {limit} bytes")
    return data.decode("utf-8")


def _number(value: Any) -> float | None:
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        return None
    return float(value) if value == value and value >= 0 else None


def _text(value: Any) -> str:
    return str(value or "").strip()[:MAX_TEXT_CHARS]


def _fit_line(recipe: dict[str, Any]) -> dict[str, Any]:
    # ram_gib is set when a model spills from VRAM into system memory; the
    # engine and Omarchy's own panel judge the fit on it before memory_gib.
    memory = _number(recipe.get("ram_gib"))
    return {
        "id": _text(recipe.get("id")),
        "name": _text(recipe.get("name")) or _text(recipe.get("id")),
        "vendor": _text(recipe.get("vendor")) or "local",
        "best": recipe.get("best") is True,
        "installed": recipe.get("installed") is True,
        "memoryGib": memory if memory is not None else _number(recipe.get("memory_gib")),
        "downloadGib": _number(recipe.get("download_gib")),
        "context": _number(recipe.get("context")),
        "decodeTokS": _number(recipe.get("decode_tok_s")),
    }


def _preference(recipe: dict[str, Any]) -> tuple[int, int]:
    return (1 if recipe.get("best") is True else 0, 1 if recipe.get("installed") is True else 0)


def summarise(catalog: Any, status: Any) -> dict[str, Any]:
    recipes = [r for r in catalog if isinstance(r, dict)] if isinstance(catalog, list) else []
    coding = [
        r for r in recipes[:MAX_MODELS * 4]
        if r.get("kind") == "text" and r.get("retired") is not True and r.get("experimental") is not True
    ]

    by_name: dict[str, list[dict[str, Any]]] = {}
    order: list[str] = []
    for recipe in coding:
        key = _text(recipe.get("name")) or _text(recipe.get("id"))
        if not key:
            continue
        if key not in by_name:
            by_name[key] = []
            order.append(key)
        by_name[key].append(recipe)

    fits: list[dict[str, Any]] = []
    blocked: list[dict[str, Any]] = []
    for key in order[:MAX_MODELS]:
        runtimes = by_name[key]
        available = [r for r in runtimes if r.get("available") is True]
        if available:
            fits.append(_fit_line(max(available, key=_preference)))
        else:
            blocked.append({
                "name": key,
                "vendor": _text(runtimes[0].get("vendor")) or "local",
                "reason": _text(runtimes[0].get("reason")),
            })
    fits.sort(key=lambda line: (0 if line["best"] else 1, 0 if line["installed"] else 1))

    status = status if isinstance(status, dict) else {}
    return {
        "ok": True,
        "hardware": {
            "ramGib": _number(status.get("ram_total_gib")),
            "vramGib": _number(status.get("vram_total_gib")),
        },
        "fits": fits,
        "blocked": blocked,
        "codingCount": len(order),
    }


def scan(directory: Path) -> dict[str, Any]:
    try:
        catalog = json.loads(read_text_capped(directory / "list.json", MAX_CATALOG_BYTES))
    except FileNotFoundError:
        return {"ok": False, "reason": "missing"}
    except (OSError, ValueError, json.JSONDecodeError) as error:
        return {"ok": False, "reason": "unreadable", "detail": _text(error)}
    try:
        status = json.loads(read_text_capped(directory / "status.json", MAX_STATUS_BYTES))
    except (OSError, ValueError, json.JSONDecodeError):
        status = {}
    return summarise(catalog, status)


def main() -> int:
    print(json.dumps(scan(state_dir()), separators=(",", ":")))
    return 0


if __name__ == "__main__":
    sys.exit(main())
