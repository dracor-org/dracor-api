# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

DraCor API is an [eXist-db](http://exist-db.org/) application providing a REST API for the [Drama Corpora Project](https://dracor.org). The backend is written entirely in **XQuery 3.1**, served via **RESTXQ** annotations within eXist-db 6.4.0.

## Commands

### Build

```sh
./build.sh          # Build XAR (EXPath package) into build/ for deployment to eXist-db
./build.sh clean    # Clean build artifacts
EXIST_USER=deploy EXIST_PASSWORD= ./deploy.sh dracor-v1-latest.xar [http://localhost:8080/exist]   # Install XAR via eXist REST
```

### Development (Docker)

```sh
docker compose up                    # Start full stack (API, frontend, metrics, Fuseki)
EXIST_PASSWORD=mysecret docker compose up   # With explicit admin password
EXIST_PASSWORD= docker compose up    # Empty password for local dev
DRACOR_BIND_ADDR=0.0.0.0 docker compose up   # Publish ports on all interfaces (default: 127.0.0.1)
```

API available at `http://localhost:8088/api/v1/`. eXist-db dashboard at `http://localhost:8080/`.

### Load Data

```sh
# Add a corpus (provide corpus.xml from a DraCor corpus repo)
curl -X POST -u admin: -d@corpus.xml -H 'Content-type: text/xml' http://localhost:8088/api/v1/corpora

# Load TEI files for a corpus
curl -X POST -u admin: http://localhost:8088/api/v1/corpora/test
```

### Testing

```sh
./test/schemathesis.sh   # OpenAPI schema-based API tests (requires running stack)
./test/dts-validator.sh  # DTS validator + DTS 1.0 contract tests in test/dts (requires running stack)
./test/admin.sh          # Admin endpoint tests in test/admin, create/delete throwaway corpora (requires running stack)
./test/oaipmh.sh [API_BASE]   # OAI-PMH smoke tests, read-only, also against staging/production (requires a loaded corpus)
./test/webhook.sh        # Test GitHub webhook integration
uv run test/citation.py  # Validate .zenodo.json, check that it agrees with CITATION.cff (title, license, keywords, authors)
```

CI runs schemathesis against a Docker Compose test stack (see [.github/workflows/test_api.yml](.github/workflows/test_api.yml)).

### Formatting

```sh
pnpm install                 # Install prettier + prettier-plugin-xquery (dev tooling only, not part of the XAR)
pnpm format                  # Format all XQuery files (.xq, .xqm, .xql); config in .prettierrc.json
pnpm format:check            # Check formatting without writing
yamllint .                   # Lint YAML files
npx @redocly/cli lint api.yaml   # Lint the OpenAPI document (config: redocly.yaml)
```

### VS Code Integration

```sh
cp .existdb.json.tmpl .existdb.json   # Configure eXist-db VS Code extension
```

The extension syncs the working directory to `/db/apps/dracor-v1` in a running eXist instance.

## Architecture

### Technology Stack

- **XQuery 3.1** — all server-side logic
- **RESTXQ** — REST endpoint declarations via XQuery function annotations (`%rest:GET`, `%rest:path`, etc.)
- **eXist-db 6.4.0** — XML database and application server
- **TEI XML** — data format for dramatic texts
- **OpenAPI 3.0** — API specification in [api.yaml](api.yaml)

### Modules (`modules/`)

| File | Role |
|------|------|
| `api.xqm` | All REST API endpoints (`/v1/...`) |
| `dts.xqm` | Distributed Text Services (DTS) API (`/v1/dts`) |
| `util.xqm` | Shared utilities: text extraction, network metrics, data transformation |
| `config.xqm` | Configuration management (reads from `/db/dracor/config-v1.xml`) |
| `rdf.xqm` | RDF/linked data generation |
| `metrics.xqm` | Character network metrics computation |
| `webhook.xqm` | GitHub webhook handler with HMAC-SHA-1 validation |
| `load.xqm` | Corpus loading logic |
| `github.xqm` | GitHub API calls |
| `wikidata.xqm` | Wikidata API integration |
| `trigger.xqm` | Collection trigger on the corpora; only schedules sync jobs |
| `queue.xqm` | Scheduling of sync jobs (kept lightweight, imported by the trigger) |
| `sync.xqm` | Updates derived data of plays (metrics, sitelinks, RDF, Fuseki), pending checks |

### Background Jobs (`jobs/`)

Async jobs scheduled via eXist's job scheduler:
- `load-corpus.xq` — fetches the corpus archive from GitHub and updates the database: only changed TEI files are stored (per-play `git.xml` records the archive file's hash and the stored `tei.xml` modification time), plays missing from the archive and any unexpected files are removed
- `process-webhook-delivery.xq` — processes queued GitHub webhook deliveries
- `sitelinks.xq` — syncs Wikidata sitelinks
- `sync-play.xq` / `sync-corpus.xq` — update the derived data of a play, or drop a removed corpus from Fuseki
- `reconcile.xq` — schedules sync for all plays whose derived data is out of date and for left-over Fuseki graphs of plays that no longer exist, and restores missing Fuseki graphs of synced plays (e.g. after Fuseki was set up again with an empty store) from the stored `rdf.xml` (scheduled by `post-install.xq` to run a minute after each deploy; since scheduled jobs are lost when eXist-db restarts, it should also run once after startup from `conf.xml`)

### Derived Data Sync

eXist-db runs triggers while holding write locks up to `/db`, blocking all other queries, and compiles the trigger module for every event. The trigger therefore does no work itself: for every stored `tei.xml` and every deleted play or corpus collection it schedules a `sync-play-*` or `sync-corpus-*` job (10 s delay by default, `DRACOR_SYNC_DELAY`; a job of the same name that hasn't fired yet absorbs further changes). The jobs look at the current database state, so they are idempotent and order-independent. A sync stores nothing if the network metrics can't be calculated, and stops and reschedules itself if the `tei.xml` changes while it runs. A failed sync job is retried up to 6 times, after 1 minute and then twice as long each time (about an hour in all); a change arriving meanwhile waits for the retry. After a successful sync, `sync.xml` in the play collection records the `tei.xml` modification time; a play is pending when that doesn't match. Endpoints returning metrics, sitelinks or RDF send `X-Accel-Expires: 0` while the play (or any play of the corpus) is pending, so nginx doesn't cache them. `/update-status` reports the number of pending jobs as `pendingSyncs`.

### Database Layout

```
/db/apps/dracor-v1/        Application files (XQuery modules, resources)
/db/dracor/                Data root
/db/dracor/corpora/        TEI documents organized by corpus/play
/db/dracor/webhook/        Queued webhook delivery records
/db/dracor/config-v1.xml   Runtime configuration
/db/dracor/secrets.xml     Webhook + Fuseki secrets
```

### GitHub Webhook Flow

```
GitHub push → POST /webhook/github
  → webhook.xqm: HMAC-SHA-1 validation
  → Store delivery in /db/dracor/webhook/
  → Schedule async job: process-webhook-delivery.xq
  → Fetch updated TEI files from GitHub
  → Update documents in /db/dracor/corpora/
```

### External Integrations

- **Wikidata** — author/play metadata enrichment via SPARQL, using the QLever-based query service at `query-next.wikidata.org` (it requires `Accept: application/sparql-results+xml`; `application/xml` gets a 500)
- **Fuseki** — RDF triple store (configured via `FUSEKI_SERVER` env var)
- **dracor-metrics service** — separate service for network metrics (configured via `METRICS_SERVER` env var)

### Key Environment Variables

| Variable | Purpose |
|----------|---------|
| `EXIST_PASSWORD` | eXist-db admin password |
| `DRACOR_API_BASE` | Public API base URL |
| `DRACOR_ID_BASE` | Base of identifier URIs (optional; defaults to `https://dracor.org/id`, also on staging and dev) |
| `DRACOR_SYNC_DELAY` | Seconds before derived data is synced after a change (optional; defaults to 10, 5 in the test stack) |
| `FUSEKI_SERVER` | Fuseki triple store URI |
| `FUSEKI_SECRET` | Fuseki admin password |
| `METRICS_SERVER` | Metrics service URI |
| `GITHUB_WEBHOOK_SECRET` | GitHub webhook shared secret |
| `GITHUB_TOKEN` | Token for the GitHub API used when loading corpora (optional; without it GitHub allows 60 requests per hour and IP address; set but empty removes a stored token; a rejected token falls back to anonymous requests; the test stack passes it through, CI sets it) |

These variables are read by `post-install.xq` (runs as admin) and written to `/db/dracor/config-v1.xml` and `/db/dracor/secrets.xml` on every package install; unset variables keep the stored value. Regular API code can't read them: `environment-variable()` returns nothing for non-DBA users. So a value can be changed either by setting the variable and redeploying the package, or by writing it into the documents directly. The DraCor servers do the latter: the api role of dracor-org-deployment writes `api-base`, `fuseki` and `gh-webhook` on every playbook run and sets none of these variables, so secrets don't appear in the eXist-db service environment.

### Build & Deployment

- `build.sh` produces a `.xar` EXPath package deployable to any eXist-db instance (requires only `git`, `sed` and `zip`; the version comes from `git describe` or the `VERSION` env var). Files to include in the package are listed explicitly in the script
- `deploy.sh` installs a XAR into a running eXist-db via its REST interface (PUT the XAR to `/db/system/deploy`, then a REST query that undeploys/removes every installed version of the package and calls `repo:install-and-deploy-from-db`). Credentials come from `EXIST_USER`/`EXIST_PASSWORD`
- `.github/workflows/deploy.yml` builds the XAR and runs `deploy.sh` through an SSH tunnel: `dev` on manual dispatch, `staging` on push to `main` and on pre-release, `production` on release. per-server settings (`DEPLOY_KEY`, `EXIST_USER`, `EXIST_PASSWORD`, `DEPLOY_HOST`, `DEPLOY_KNOWN_HOSTS`) live in GitHub environments of the same names (see README), all set by `deploy-key.sh` of dracor-org-deployment. Each `DEPLOY_KEY` only allows the user `github` a tunnel to `localhost:8080`. `EXIST_USER` is the server's dba user `deploy`, since the servers refuse REST queries from `admin`
- `Dockerfile` is a multi-stage build: `build.sh` builds the XAR, then it's installed into an eXist-db image
- `entrypoint.sh` adjusts eXist's config files with `adjust-conf-files.xsl` on every start. `EXIST_XQUERY_SUBMISSION` (default `authenticated`) and `EXIST_XUPDATE_SUBMISSION` (default `disabled`) set who may send XQuery/XUpdate to the REST interface. eXist 6.4.x refuses XQuery from `admin` with `authenticated` (it compares the user ID with `GUEST_GROUP_ID`, fixed in 7.0), so on first start the entrypoint creates the dba user `EXIST_DEPLOY_USER` (`EXIST_DEPLOY_PASSWORD`); the compose setups call it `deploy` and `deploy.sh` and the admin tests use it there
- `compose.yml` — production-like orchestration (API + frontend + metrics + Fuseki)
- `compose.t.yml` — overlay for CI test runs
- `compose.dev.yml` — development overlay (builds locally; uses hardcoded dev secrets `qwerty`)
- eXist-db dependencies (`expath-crypto-module`, `openapi`, `functx`) are auto-deployed via `/opt/exist/autodeploy`
- `post-install.xq` runs after XAR deployment: creates or updates `/db/dracor/config-v1.xml` and `secrets.xml` from environment variables (see above), and sets SETUID permissions on webhook and sitelinks modules

### XQuery Coding Patterns

**RESTXQ endpoint return shape**: Endpoints returning 200 with no custom headers can return the response body directly (JSON map/array or XML). A leading `<rest:response><http:response status="NNN"/></rest:response>` is only needed when setting a non-200 status code or emitting custom headers.

**JSON output**: Endpoints returning JSON require the `%output:method("json")` function annotation. XQuery 3.1 map/array constructors serialize directly — no `serialize()` call needed.

**Error handling**: Modules raise typed errors using `error(QName, message)` with namespace-qualified codes (e.g., `$dutil:invalid-corpus-document`). Callers catch specific codes via `catch $dutil:invalid-corpus-document { ... }` before a wildcard `catch * { ... }` fallback.

**Logging**: Use `util:log("info", $message)` for application logs (written to eXist log files) and `util:log-system-out($message)` for container stdout (visible in `docker compose logs`).

**OpenAPI spec**: `api.yaml` is the static source; when served at `/v1/openapi.yaml`, `api.xqm` dynamically replaces hardcoded server URLs with `$config:api-base` and injects the current package version.
