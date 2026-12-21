> [!WARNING]
> This deployment method is intended for development and testing environments only. <br />
> For production deployments, please refer to the official installation guides.

## Documentation

The Bublik Docker setup documentation is available in two locations:

1. [Official Documentation](https://ts-factory.github.io/bublik-release/docker/setup) - Contains comprehensive setup guides and reference material
2. Instance-specific Documentation - Available at `<bublik_url>/<prefix>/docs` on your deployed instance

   For example: `https://ts-factory.io/bublik/docs/`

This documentation covers installation, configuration, usage guidelines and troubleshooting information.

## Live logs

TE runs can publish their raw log while they run, so that Bublik shows them
before they end. Turn it on with `LIVE_LOGS_ENABLED=1` in `.env`; the
settings are described in the "Live logs" section of `.env.example`. Engine
hosts publish with TE's `scripts/te_live_publish`, which Dispatcher starts
with `--live-publish`.

The log of a run is kept on the spool's disk (`LIVE_LOGS_STORAGE=local`, the
default) or in the bundled SeaweedFS (`LIVE_LOGS_STORAGE=s3`). Switching is
safe at any time: a run keeps the place it started with.

Their imports run in a worker of their own, `celery-live`, so that a burst of
live runs takes neither the web server's workers nor the final imports'.
`.env.example` says which limits there are and when to change them.

For engine hosts to upload straight to SeaweedFS, bypassing django
(`LIVE_LOGS_S3_UPLOAD_ENDPOINT`), they must reach its S3 port, which
listens on 127.0.0.1 only. Put a proxy in front of it that passes the
`Host` header on unchanged (the upload URLs are signed for that host and
port), and set `LIVE_LOGS_S3_UPLOAD_ENDPOINT` to the URL the engine hosts
use. An nginx server block for it:

```nginx
server {
    listen 8334;                    # LIVE_LOGS_S3_UPLOAD_ENDPOINT=http://<this host>:8334
    client_max_body_size 64m;       # LIVE_LOGS_CHUNK_MAX
    location / {
        proxy_pass http://127.0.0.1:8333;
        proxy_set_header Host $http_host;
        proxy_request_buffering off;
    }
}
```

Without it, publishers send everything through django, which keeps the
chunks in SeaweedFS all the same.

## E2E workflow

Four commands cover the whole loop:

| Command | Does |
|---------|------|
| `task e2e:up` | Build the images, start the E2E stack, and wait until the API, UI, logs and Celery all answer. |
| `task e2e:seed` | Generate the fixture runs and import them, then create the plan's classification issues and rules. On a seeded stack it skips the runs and only resumes the classification; it fails if `e2e/plan.yaml` changed since that seed (see below). Pass `E2E_CLASSIFY=0` to skip the classification. |
| `task e2e:test` | Run the Playwright suite against it. |
| `task e2e:down` | Stop the stack, keeping its database and fixtures so the next `up` starts with the same data. |

A typical session:

```bash
task e2e:up
task e2e:seed    # first run seeds; later runs are a no-op while the plan is unchanged
task e2e:test
task e2e:down
```

`task e2e:up` rebuilds the images, so changes in `bublik-ui` reach the suite
only through it — the served UI is baked into the image.

Arguments after `--` go to Playwright, so `task e2e:test -- --grep @smoke`
narrows the run and `task e2e:test -- --ui --ui-host=127.0.0.1 --ui-port=0`
opens the interactive UI mode. `task --list-all` adds two more: `e2e:logs`
(`task e2e:logs -- -f celery`) and `e2e:types:check`.

To throw everything away rather than just stopping:

```bash
docker compose -f docker-compose.yml -f docker-compose.db.yml down --volumes
python3 scripts/e2e.py clean    # fixtures, manifest, reports, traces, auth state
```

Do this after editing `e2e/plan.yaml` on a seeded stack too. A seeded stack is
never regenerated in place, so `task e2e:seed` refuses to go on with a plan that
changed since the seed and prints these commands with the environment filled in.

Both need the E2E environment — `COMPOSE_PROJECT_NAME=bublik-e2e` and
`BUBLIK_DOCKER_DATA_DIR=./data/e2e` — or they will act on the production stack.

### The fixture campaign

The default campaign is versioned in `e2e/plan.yaml`. Validate it and see what
it expands to — without generating anything — with:

```bash
bublik-e2e plan --plan e2e/plan.yaml            # 48 runs, 5 dates with runs, 1 empty, ...
bublik-e2e plan --plan e2e/plan.yaml --by conclusion  # or --by fixture
```

Each day lists one run group per line, `[fixture.]conclusion[@mix][+ui|+live]=count`:

```yaml
days:
  2026-04-19: []                  # a planned empty day
  2026-04-20:
    - basic.ok@healthy=1
    - net-drv-ts.nok-warning@warn=1
    - basic.ok@healthy+ui=1       # imported through the UI form by Playwright
    - basic.ok@healthy+live=1     # uploaded as a run in progress by Playwright
```

A `+live` run is never imported by the seed. `bublik-e2e` writes its raw log,
steps file, start metadata and bundle tar under `<publish dir>/.live/<id>/`
(paths in the manifest's `live` block), and each `@live` scenario uploads a
run of its own from them to the live logs API, then hands it over. The E2E
stack runs with `LIVE_LOGS_ENABLED=1`. Each `+live` run ends with a source
import of its bundle from the log server, which takes the live run over.

The plan's `runs:` total is asserted against what the days expand to, so an edit
that adds or drops a run fails loudly. Parsing, validation and seeding all live
in the `bublik-e2e` CLI (`bublik-e2e plan/generate/run --plan e2e/plan.yaml`);
`bublik-e2e schema --kind plan` prints the plan's JSON Schema. Run the local
helpers' tests with `python3 -m unittest tests/test_e2e.py`.

E2E uses a separate Compose project and defaults its bind-mounted data to
`data/e2e`. The production Compose files still bind fixed host ports, so stop
the normal stack before starting E2E; the two stacks cannot run concurrently
without overriding all conflicting ports.
