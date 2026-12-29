[SPDX-License-Identifier: Apache-2.0]::
[SPDX-FileCopyrightText: 2026 Konstantin Ushakov]::

# Log upload endpoint

`POST <URL_PREFIX>/logs-upload/` takes one TE log tar as the request body
and publishes it the way `publish-incoming-logs` does for a tar dropped
into the incoming directory: the tar is unpacked into the logs tree and
Bublik is asked to import the run. The reply comes when that is done, so
the sender knows whether the logs were published.

It accepts two kinds of tar, both made by Test Environment:

- the tar of a finished run (`dispatcher.sh --publish=<script>`);
- live tars of a run that is still going
  (`dispatcher.sh --live-publish=<script>`): deltas of the log so far, so
  that the run can be seen in Bublik before it ends.

The endpoint needs the log server scripts of a Test Environment that
supports live log publishing (`publish-logs-unpack.sh` with option `-j`),
for both kinds of tar. With older scripts every upload is answered with
500.

## Setup

Set `TE_LOGS_UPLOAD_TOKEN` in `.env` and recreate `te-log-server`:

```bash
openssl rand -hex 32    # the value for TE_LOGS_UPLOAD_TOKEN
```

While the token is empty the endpoint refuses every upload. The sender
passes the same value as a bearer token. Use HTTPS in front of the stack
if the network between the sender and Bublik is not trusted: the token
and the logs travel in the request.

## Request and replies

```bash
curl -sS -X POST -H "Authorization: Bearer ${TOKEN}" \
     -H "Content-Type: application/x-tar" \
     --data-binary @logs.tar http://<bublik>/logs-upload/
```

The reply is always one JSON object:

| Status | Body                                               | Meaning                          |
| ------ | -------------------------------------------------- | -------------------------------- |
| 200    | `{"status": "ok", "path": "<subpath>"}`            | published                        |
| 409    | `{"status": "resend"}`                             | live tar: send the whole state   |
| 400    | `{"status": "error", "message": "..."}`            | the tar is refused               |
| 401    | `{"status": "error", "message": "..."}`            | no or wrong token                |
| 503    | `{"status": "error", ..., "retry": true}`          | busy, send it again later        |
| 500    | `{"status": "error", ..., "fault": "server"}`      | the server failed                |

An empty POST with a valid token is answered with 400, which a sender can
use to check the endpoint and the token before a run.

## How it works

- nginx passes the request to the log server without buffering the body
  and with no size limit; a request without a bearer token is refused by
  nginx before its body is read.
- Apache runs the `te-logs-upload` CGI. It checks the token, stores the
  body in the spool (`/home/te-logs/upload`, a directory of
  `BUBLIK_DOCKER_DATA_DIR`) and runs `publish-logs-unpack.sh` on it with
  the settings of `publish-incoming-logs`.
- The CGI answers within 280 seconds; Apache and nginx wait 300 seconds.
- Only refused tars (400) are kept, in the bad directory, at most 1 GiB
  of them. An upload must leave 1 GiB of free space besides itself and
  its unpacked copy.
- Uploads left in the spool by a restart are removed when the log server
  starts.

## Tests

```bash
python3 -m unittest tests/test_te_logs_upload.py -v
```

They check how the result of the unpack script becomes the HTTP status
and the reply; a stub stands in for the script.
