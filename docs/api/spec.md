# HTTP API

The dashboard exposes the following routes (source of truth: `app/routes.json`).

| Method | Path          | Description                |
| ------ | ------------- | -------------------------- |
| GET    | `/api/health` | Liveness probe             |
| GET    | `/api/status` | Pipeline status            |
| POST   | `/api/report` | Submit a fresh-check report |

All routes expect a JSON body where required and return JSON responses.