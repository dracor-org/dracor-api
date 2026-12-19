# DraCor API

This is the [eXistdb](http://exist-db.org/) application providing the API for
https://dracor.org.

The API Documentation is available at https://dracor.org/doc/api/.

## Getting Started

```sh
git clone https://github.com/dracor-org/dracor-api.git
cd dracor-api
docker compose up
# load data, see below
```

We provide a [compose.yml](compose.yml) that allows to run an
eXist database with `dracor-api` locally, together with the supporting
[dracor-metrics service](https://github.com/dracor-org/dracor-metrics) and a
triple store. With [Docker installed](https://docs.docker.com/get-docker/)
simply run:

```sh
docker compose up
```

This pulls the necessary images from Docker Hub and starts the respective
containers. The **eXist database** will become available under
http://localhost:8080/. To check that the DraCor API is up run

```sh
curl http://localhost:8088/api/v1
```

By default, when you run `docker compose up` for the first time, a password for
the admin user of the eXist database is generated and printed to the console. If
you instead want to use a specific password use the `EXIST_PASSWORD` environment
variable like this:

```sh
EXIST_PASSWORD=mysecret docker compose up
```

To use the database with an empty password, e.g. on a local machine, run:

```sh
EXIST_PASSWORD= docker compose up
```

The docker-compose setup also includes a
[DraCor frontend](https://github.com/dracor-org/dracor-frontend) connected to
the local eXist instance. It can be accessed by opening http://localhost:8088/
in a browser.

The compose setups publish their ports on `127.0.0.1` only. To reach them from
other machines, e.g. when Docker runs on a remote host or in a VM, set
`DRACOR_BIND_ADDR` to the address to publish on:

```sh
DRACOR_BIND_ADDR=0.0.0.0 docker compose up
```

A client that resolves `localhost` to the IPv6 address `::1` and doesn't fall
back to IPv4 can't connect; use `127.0.0.1` instead of `localhost` with it.

### Configuration of the Docker image

When running the `dracor/api` image without the compose files of this
repository, set the following environment variables for the container. The
image itself doesn't set any of them.

| Variable                | Default if never set                    |
| ----------------------- | --------------------------------------- |
| `DRACOR_API_BASE`       | `https://dracor.org/api/v1`             |
| `DRACOR_ID_BASE`        | `https://dracor.org/id`                 |
| `FUSEKI_SERVER`         | `http://localhost:3030/dracor/`         |
| `METRICS_SERVER`        | `http://localhost:8030/metrics`         |
| `FUSEKI_SECRET`         | empty                                   |
| `GITHUB_WEBHOOK_SECRET` | empty (webhook disabled)                |
| `GITHUB_TOKEN`          | empty (60 GitHub API requests per hour) |

The values are stored in `/db/dracor/config-v1.xml` and `/db/dracor/secrets.xml`
whenever the package is installed. Variables that are set replace the stored
values; unset (or empty) variables keep them. Only `GITHUB_TOKEN`, if set but
empty, removes a stored token.

In the Docker image the package is only installed on the first start, i.e. with
an empty data volume. With an existing data volume eXist DB keeps the installed
version: neither a restart nor a newer image installs the package again, so
changed variables are not applied either. To apply them, or to upgrade the API
in an existing database, install the package with `deploy.sh` (see
[Deployment](#deployment)).

The following variables configure eXist DB itself. The two submission settings
are applied on every start of the container.

| Variable                   | Default         | Description                                                                        |
| -------------------------- | --------------- | ---------------------------------------------------------------------------------- |
| `EXIST_XQUERY_SUBMISSION`  | `authenticated` | who may send XQuery to the REST interface (`disabled`, `enabled`, `authenticated`) |
| `EXIST_XUPDATE_SUBMISSION` | `disabled`      | the same for XUpdate                                                               |
| `EXIST_DEPLOY_USER`        | not set         | name of a dba user to create, e.g. for `deploy.sh`                                 |
| `EXIST_DEPLOY_PASSWORD`    | generated       | its password; empty only if set explicitly and `EXIST_ENV` is `development`        |

The DraCor API itself doesn't use the REST interface, only `deploy.sh` and the
admin tests do. With `authenticated`, eXist DB 6.4 refuses XQuery from the
`admin` user as well (fixed in eXist DB 7.0), so use another dba user for them.
The image creates `EXIST_DEPLOY_USER` along with the admin password, i.e. only
on the first start with an empty data volume; a generated password is printed
to the console. The compose setups name it `deploy`, with an empty password in
the development and test setups.

Up to version 1.5.0-rc.3 the image allowed anyone to send XQuery and XUpdate
to the REST interface. To keep that behaviour, set `EXIST_XQUERY_SUBMISSION`
and `EXIST_XUPDATE_SUBMISSION` to `enabled`.

An existing data volume has no deploy user, as the image creates it only on
the first start. To add one, start the container once with
`EXIST_XQUERY_SUBMISSION=enabled` and create a dba user as admin:

```sh
curl -G -u admin:secret 'http://localhost:8080/exist/rest/db?_wrap=no' \
  --data-urlencode '_query=sm:create-account("deploy", "password", "dba")'
```

Then restart the container without `EXIST_XQUERY_SUBMISSION`.

### Load Data

To load corpus data into the database use the DraCor API calls. First [add a
corpus](https://dracor.org/doc/api/#operations-admin-post-corpora):

```sh
curl https://raw.githubusercontent.com/dracor-org/testdracor/main/corpus.xml | \
curl -X POST \
  -u admin: \
  -d@- \
  -H 'Content-type: text/xml' \
  http://localhost:8088/api/v1/corpora
```

Then
[load the TEI files](https://dracor.org/doc/api/#operations-admin-load-corpus)
for the newly added corpus (in this case `test`):

```sh
curl -X POST -u admin: http://localhost:8088/api/v1/corpora/test
```

This may take a while. Eventually the added plays can be listed with

```sh
curl http://localhost:8088/api/v1/corpora/test
```

With [jq](https://stedolan.github.io/jq/) installed you can pretty print the
JSON output like this:

```sh
curl http://localhost:8088/api/v1/corpora/test | jq
```

## Test Setup

For running the schemathesis test suite (see [test/schemathesis.sh](test/schemathesis.sh))
or for iterating on the code with a small, reproducible dataset, use the test
compose overlay [compose.t.yml](compose.t.yml). Unlike the default setup, this
one builds the API image locally from the current working tree and
automatically loads the test corpus.

```sh
COMPOSE_FILE=compose.yml:compose.t.yml docker compose up --build --wait
```

- `--build` forces a rebuild of the API image from the current sources.
- `--wait` blocks until the `loadtest` service has finished registering and
  loading the [testdracor](https://github.com/dracor-org/testdracor) corpus,
  so the stack is only reported ready once test data is available.

In this setup the API is served on port **8081** (not 8088):

```sh
curl http://localhost:8081/exist/restxq/v1
curl http://localhost:8081/exist/restxq/v1/corpora/test
```

Once the stack is up you can run the schemathesis suite locally:

```sh
./test/schemathesis.sh
```

The DTS endpoints are additionally tested with the
[DTS validator](https://github.com/distributed-text-services/validator) and
with DraCor's own DTS contract tests in [test/dts](test/dts), which check rules
of the DTS 1.0 specification the validator does not cover. Both need Python
3.10 or newer; the script installs the validator into `test/.dts-validator`
and writes HTML and JUnit reports to `dts-reports/`:

```sh
./test/dts-validator.sh
# or against another DTS API; the contract tests check the `test` corpus
# unless other corpora are given with --corpus (or --all-corpora)
./test/dts-validator.sh http://localhost:8088/api/v1/dts --corpus bash
```

A deployed API (staging by default) can be validated with the manually
triggered [DTS Validator](.github/workflows/dts-validator.yml) workflow.

### Reset from scratch

The API image built by the test overlay is tagged `dracor/api-test` and may
persist across runs, along with the eXist-db data volume. To start over with a
freshly compiled image and an empty database:

```sh
COMPOSE_FILE=compose.yml:compose.t.yml docker compose down --volumes --rmi local
COMPOSE_FILE=compose.yml:compose.t.yml docker compose up --build --wait
```

- `--volumes` deletes the named volumes (including the eXist-db data volume).
- `--rmi local` removes the locally built `dracor/api-test` image so the next
  `up` recompiles it from scratch.

## Linting the OpenAPI Document

Changes to [api.yaml](api.yaml) are checked with
[Redocly CLI](https://redocly.com/docs/cli/) in CI (see
[lint-openapi.yml](.github/workflows/lint-openapi.yml)). The rules are
configured in [redocly.yaml](redocly.yaml). To run the linter locally:

```sh
npx @redocly/cli lint api.yaml
```

## VS Code Integration

For the [Visual Studio Code](https://code.visualstudio.com) editor an [eXist-db
extension](https://marketplace.visualstudio.com/items?itemName=eXist-db.existdb-vscode)
is available that allows syncing a local working directory with an eXist
database thus enabling comfortable development of XQuery code.

We provide a [configuration template](.existdb.json.tmpl) to connect your
`dracor-api` working copy to the `dracor-v1` workspace in a local eXist database
(e.g. the one started with `docker compose up`).

After installing the VS Code extension copy the template to create an
`.existdb.json` configuration file:

```sh
cp .existdb.json.tmpl .existdb.json
```

Adjust the settings if necessary and restart VS Code. You should now be able to
start the synchronization from a button in the status bar at the bottom of the
editor window.

## XAR Package

To build a `dracor-api` XAR [EXPath](http://expath.org/spec/pkg) package that
can be installed via the dashboard of any eXist DB instance you can just run:

```sh
./build.sh
```

The package is written to the `build` directory. It only requires `git`, `sed`
and `zip`.

## Deployment

The `deploy.sh` script installs a XAR package into a running eXist DB using its
REST interface, replacing any installed version of `dracor-api`. The corpus data
remains untouched. To deploy to a local instance of the development or test
setup, use their deploy user (see
[Configuration of the Docker image](#configuration-of-the-docker-image)):

```sh
EXIST_USER=deploy EXIST_PASSWORD= ./deploy.sh dracor-v1-latest.xar
```

For a remote server open an SSH tunnel to its eXist port first and pass the
tunnel URL. The DraCor servers refuse REST queries from `admin`, so use their
dba user `deploy`:

```sh
ssh -N -L 8888:localhost:8080 user@dev.dracor.org &
EXIST_USER=deploy EXIST_PASSWORD=secret ./deploy.sh dracor-v1-latest.xar http://localhost:8888/exist
```

The [Deploy](.github/workflows/deploy.yml) GitHub workflow does the same for the
DraCor servers:

| Environment  | Deployed when                                   |
| ------------ | ----------------------------------------------- |
| `dev`        | run manually from the Actions tab               |
| `staging`    | pushed to `main`, or a pre-release is published |
| `production` | a release is published                          |

The deployment branch rules of the environments restrict `staging` and
`production` to `main` and tags (which only organization admins can create), so
a manual run can deploy other branches only to `dev`.

Everything specific to a server is configured in a
[GitHub environment](https://docs.github.com/en/actions/how-tos/deploy/configure-and-manage-deployments/manage-environments)
of the same name:

| Name                 | Type     | Description                                          |
| -------------------- | -------- | ---------------------------------------------------- |
| `DEPLOY_KEY`         | secret   | SSH key of the user `github` on the server           |
| `EXIST_USER`         | secret   | eXist DB user: the dba user `deploy`                 |
| `EXIST_PASSWORD`     | secret   | password of `EXIST_USER`                             |
| `DEPLOY_HOST`        | variable | server host name, e.g. `dev.dracor.org`              |
| `DEPLOY_KNOWN_HOSTS` | variable | the server's SSH host key(s) in `known_hosts` format |
| `EXIST_PORT`         | variable | eXist port on the server (default `8080`)            |

Each environment has its own `DEPLOY_KEY`, which the server only accepts for a
tunnel to `localhost:8080`. It is generated with `deploy-key.sh` of
[dracor-org-deployment](https://github.com/dracor-org/dracor-org-deployment),
which also sets `DEPLOY_HOST`, `DEPLOY_KNOWN_HOSTS`, `EXIST_USER` and
`EXIST_PASSWORD`; `deploy-key.sh --secrets-only` updates only the last two,
e.g. after a password change. `EXIST_USER` has to be the server's dba user
`deploy`: the servers refuse REST queries from `admin` (eXist 6.4 with XQuery
submission restricted to authenticated users).

`staging` and `production` only deploy `main` and release tags, which only org
owners can push or tag without a review.

## Webhook

The DraCor API provides a webhook (`/webhook/github`) that can trigger an update
of the corpus data when the configured GitHub repository for the corpus changes.

_Note:_ For the webhook to work, the shared secret between DraCor and GitHub
needs to be stored as `gh-webhook` in `/db/dracor/secrets.xml` in the database.
When the `GITHUB_WEBHOOK_SECRET` environment variable of eXist DB is set, the
package installation writes it there.

## How to Contribute

See our [CONTRIBUTING](CONTRIBUTING.md) document. For ways to get in touch with
the team see https://dracor.org/doc/get-in-touch.

## License

dracor-api is [MIT licensed](./LICENSE).
