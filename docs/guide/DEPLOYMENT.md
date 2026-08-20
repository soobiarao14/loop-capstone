# Deploying loop-docs-cleaner

The service has no third-party runtime dependencies.

## Install

Install dependencies: `pip install -r app/requirements.txt`

## Run

Run the app from `app/src/server.py`.

The service listens on port 8080. Set `PORT` to override.

## Health check

`curl http://127.0.0.1:8471/api/health`