# Static API mirror (experiment)

`modules/static.xqm` writes the outputs of the GET endpoints of a running
DraCor API to files, so the API can be served by a static web server without
eXist-db (dracor-api discussion #472, direction A). Every file is fetched from
the API itself over HTTP, so it has the same bytes as the API response; only
the base URL is replaced by the one the mirror is served under.

## Try it

```sh
mkdir -p static-out && chmod 777 static-out   # eXist-db runs as uid 1001
docker compose -f compose.yml -f compose.static.yml up -d --build
# load a corpus, e.g. gersh
curl -X POST -u admin: -H 'Content-Type: application/json' \
  -d '{"name":"gersh","title":"German Shakespeare Drama Corpus","repository":"https://github.com/dracor-org/gershdracor"}' \
  http://localhost:8080/exist/restxq/v1/corpora
curl -X POST -u admin: http://localhost:8080/exist/restxq/v1/corpora/gersh
```

When `/update-status` no longer shows `pendingSyncs`, run as admin (eXide, or
a query to the REST interface):

```xquery
import module namespace static = "http://dracor.org/ns/exist/v1/static"
  at "/db/apps/dracor-v1/modules/static.xqm";
static:generate("/static-out", "http://localhost:8089/api/v1", map {"corpora": "gersh"})
```

The options are `corpora` (default: all), `wikidata` (snapshot
`/wikidata/author/{id}` of the authors and editors, default true), `source`
(API to fetch from, default this instance) and `force` (generate although sync
jobs are pending). The function returns a report with timings per endpoint,
which is also written to `report.json` in the target directory.

- <http://localhost:8087>: frontend using eXist-db
- <http://localhost:8089>: frontend using the static mirror
- <http://localhost:8090/api/v1>: the mirror (nginx)

## Layout and serving

A file is written at the path of the base URL plus the API path, with the
extension of the content type, because a path can be a resource and the parent
of others (`corpora/gersh.json` and `corpora/gersh/plays/...`). Query strings
are appended with `@` (`corpora@include=metrics.json`,
`spoken-text@sex=FEMALE.txt`), and variants by `Accept` get the extension of
their type (`characters.json`, `characters.csv`). `nginx/` holds map files
for the redirects of `/id/{id}`.

`nginx/dracor-static.conf` serves this layout: `try_files` picks the file by
the `Accept` header (JSON by default, as in the API), maps the materialised
query strings, sends the content types spelled as eXist-db does, the CORS
headers of dracor.org and `Cache-Control: no-store` for `/` and `/info`, and
redirects `/id/{id}` with 303 by `Accept`, like the API.

## Covered

`/`, `/info`, `/corpora` (also `?include=metrics`), `/openapi`,
`/openapi.yaml`, `/resources`, `/characters`, `/character/{id}`,
`/wikidata/author/{id}` (snapshot), `/id/{id}` (redirects), and for each
corpus `/corpora/{c}`, `/metadata` (JSON and CSV), `/metadata/csv`, and for
each play the play JSON, `metrics`, `tei`, `txt`, `rdf`,
`networkdata/{csv,gexf,graphml}`, `relations/{csv,gexf,graphml}` (if any),
`characters` (JSON and CSV), `characters/csv`, `spoken-text` (also
`?sex=FEMALE|MALE|UNKNOWN`), `spoken-text-by-character` (JSON and CSV),
`stage-directions`, `stage-directions-with-speakers`.

## Not covered

- `spoken-text` with `role`, `relation*` or several sexes: 404
- `/corpora/{c}/word-frequencies/{elem}`, `/wikidata/mixnmatch`,
  `/update-status`, DTS, OAI-PMH
- POST, PUT and DELETE (403)
- `Content-Disposition` of the `relations/*` downloads
- an `Accept` header the API refuses (e.g. JSON for `spoken-text`, 405) gets
  the resource anyway
