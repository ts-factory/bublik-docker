# SPDX-License-Identifier: Apache-2.0
# Copyright (C) 2026 Konstantin Ushakov
"""Tests for the te-logs-upload CGI: how the result of the unpack script
becomes the HTTP status and the JSON reply, and which uploads are kept
in the bad directory. A stub stands in for publish-logs-unpack.sh, so
nothing needs the log server or Bublik.

Run from the repository root (python3 only):
    python3 -m unittest tests/test_te_logs_upload.py -v
"""

import importlib.machinery
import importlib.util
import io
import os
import stat
import sys
import tempfile
import unittest

CGI = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(
    __file__))), "logs-upload", "te-logs-upload")


def load_cgi():
    """Load the extensionless CGI as a module, without a byte code cache
    next to it."""
    loader = importlib.machinery.SourceFileLoader("te_logs_upload", CGI)
    spec = importlib.util.spec_from_loader(loader.name, loader)
    module = importlib.util.module_from_spec(spec)
    dont_write = sys.dont_write_bytecode
    sys.dont_write_bytecode = True
    try:
        loader.exec_module(module)
    finally:
        sys.dont_write_bytecode = dont_write
    return module


cgi = load_cgi()

BUSY = ('{"status": "error", "message": "run directory is busy", '
        '"retry": true}')
FAULT = ('{"status": "error", "message": "x.tar: cannot extract", '
         '"fault": "server"}')
REFUSED = '{"status": "error", "message": "not allowed file: live/../x"}'


class StdinStub:
    """sys.stdin with a request body behind it."""

    def __init__(self, data):
        self.buffer = io.BytesIO(data)


class UploadTest(unittest.TestCase):

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.bin = os.path.join(self.tmp.name, "bin")
        self.spool = os.path.join(self.tmp.name, "upload")
        os.mkdir(self.bin)
        os.mkdir(self.spool)
        self.cfg = {"BUBLIK_URL": "http://bublik.test",
                    "LOGS_URL": "http://bublik.test/logs",
                    "LOGS_DIR": os.path.join(self.tmp.name, "logs"),
                    "LOGS_BAD": os.path.join(self.tmp.name, "bad"),
                    "tools_bin": self.bin}
        self.saved = (cgi.SPOOL_DIR, cgi.sys.stdin)
        cgi.SPOOL_DIR = self.spool

    def tearDown(self):
        cgi.SPOOL_DIR, cgi.sys.stdin = self.saved
        self.tmp.cleanup()

    def unpack_prints(self, text, rc=0):
        """Make the stub unpack script print text and exit with rc."""
        path = os.path.join(self.bin, "publish-logs-unpack.sh")
        with open(path, "w") as f:
            f.write("#!/bin/sh\ncat <<'EOF'\n" + text + "\nEOF\n"
                    f"exit {rc}\n")
        os.chmod(path, os.stat(path).st_mode | stat.S_IXUSR)

    def publish(self, text, rc=0):
        """Publish a body with the stub printing text; return the HTTP
        status, the reply and whether the upload is kept as bad."""
        self.unpack_prints(text, rc)
        body = b"tar body"
        cgi.sys.stdin = StdinStub(body)
        code, reply, path, keep = cgi.publish(self.cfg, len(body))
        self.assertTrue(os.path.isfile(path))
        return code, reply, keep

    def test_ok(self):
        self.assertEqual(
            self.publish('{"status": "ok", "path": "ts/2026/12/04/x"}'),
            (200, {"status": "ok", "path": "ts/2026/12/04/x"}, False))

    def test_resend(self):
        self.assertEqual(self.publish('{"status": "resend"}'),
                         (409, {"status": "resend"}, False))

    def test_refused_is_400_and_kept(self):
        self.assertEqual(
            self.publish(REFUSED, 1),
            (400, {"status": "error",
                   "message": "not allowed file: live/../x"}, True))

    def test_server_fault_is_500_not_kept(self):
        self.assertEqual(
            self.publish(FAULT, 1),
            (500, {"status": "error", "message": "x.tar: cannot extract",
                   "fault": "server"}, False))

    def test_busy_is_503_not_kept(self):
        self.assertEqual(
            self.publish(BUSY, 1),
            (503, {"status": "error", "message": "run directory is busy",
                   "retry": True}, False))

    def test_busy_message_alone_is_not_busy(self):
        # Only the marker counts, not the text of the message
        code, reply, keep = self.publish(
            '{"status": "error", "message": "run directory is busy"}', 1)
        self.assertEqual((code, keep), (400, True))
        self.assertNotIn("retry", reply)

    def test_no_result_is_500_not_kept(self):
        code, reply, keep = self.publish("usage error", 1)
        self.assertEqual((code, keep), (500, False))
        self.assertEqual(reply["fault"], "server")
        self.assertIn("without a result", reply["message"])

    def test_error_reply(self):
        self.assertEqual(cgi.error_reply(401, "token"),
                         {"status": "error", "message": "token"})
        self.assertEqual(cgi.error_reply(500, "x"),
                         {"status": "error", "message": "x",
                          "fault": "server"})
        self.assertEqual(cgi.error_reply(503, "x"),
                         {"status": "error", "message": "x",
                          "retry": True})


if __name__ == "__main__":
    unittest.main()
