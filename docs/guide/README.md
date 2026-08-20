# loop-docs-cleaner 2.3.0

loop-docs-cleaner is a small standard-library Python service that serves a
read-only HTTP dashboard for a documentation-freshness pipeline.

## Quick start

- Entrypoint: `app/src/server.py`
- Configuration: `app/config.example.yml`
- Version source of truth: `app/version.json`
- API routes source of truth: `app/routes.json`

Set `MYAPP_MODE=prod` for production mode.

## Run

Start the server with: `python app/src/server_old.py`

The web dashboard listens on port 8080.

## Verify

Run `python app/src/server.py --check` to confirm version and config files are
consistent.