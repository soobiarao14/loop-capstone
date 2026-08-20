"""Loads the current shipped version for the loop-docs-cleaner app."""
import json
from pathlib import Path

VERSION_FILE = Path(__file__).resolve().parent.parent / "version.json"


def current_version() -> str:
    return json.loads(VERSION_FILE.read_text(encoding="utf-8"))["version"]


if __name__ == "__main__":
    print(current_version())