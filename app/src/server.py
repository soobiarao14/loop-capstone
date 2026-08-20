"""loop-docs-cleaner embedded HTTP dashboard entrypoint.

Standard-library-only on purpose: the documentation-freshness loop must be
able to run its verification checks with zero third-party dependencies.

Run a self-check:        python app/src/server.py --check
Run the dashboard:       python app/src/server.py
"""
import argparse
import json
import os
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent.parent
VERSION_FILE = ROOT / "app" / "version.json"
ROUTES_FILE = ROOT / "app" / "routes.json"
CONFIG_FILE = ROOT / "app" / "config.example.yml"


def load_version() -> dict:
    return json.loads(VERSION_FILE.read_text(encoding="utf-8"))


def load_routes() -> dict:
    return json.loads(ROUTES_FILE.read_text(encoding="utf-8"))


def server_port() -> int:
    config = {}
    for raw in CONFIG_FILE.read_text(encoding="utf-8").splitlines():
        if "port:" in raw:
            config["port"] = int(raw.split(":", 1)[1].strip())
    return config.get("port", 8471)


def self_check() -> int:
    problems = []
    if not VERSION_FILE.exists():
        problems.append(f"missing version file: {VERSION_FILE}")
    if not ROUTES_FILE.exists():
        problems.append(f"missing routes file: {ROUTES_FILE}")
    if not CONFIG_FILE.exists():
        problems.append(f"missing config example: {CONFIG_FILE}")
    if problems:
        for p in problems:
            print("CHECK-FAIL:", p)
        return 1
    print(f"CHECK-OK version={load_version()['version']} port={server_port()}")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(prog="loop-docs-cleaner")
    parser.add_argument("--check", action="store_true", help="run a self check and exit")
    args = parser.parse_args()
    if args.check:
        return self_check()
    mode = os.environ.get("MYAPP_MODE", "dev")
    port = int(os.environ.get("PORT", str(server_port())))
    version = load_version()["version"]
    print(f"loop-docs-cleaner {version} starting (mode={mode}) on port {port}")
    return 0


if __name__ == "__main__":
    sys.exit(main())