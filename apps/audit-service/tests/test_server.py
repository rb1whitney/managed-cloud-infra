import http.client
import json
import os
import threading
import unittest

from audit_service.server import AuditStore, make_server


class TestAuditService(unittest.TestCase):
    def setUp(self):
        os.environ["AUDIT_SIGNING_KEY"] = "unit-test-signing-key"
        self.store = AuditStore(max_events=50)
        self.server = make_server("127.0.0.1", 0, self.store)
        self.port = self.server.server_address[1]
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()

    def test_healthz_and_readyz(self):
        for path in ("/healthz", "/readyz"):
            conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=3)
            conn.request("GET", path)
            resp = conn.getresponse()
            body = resp.read().decode()
            conn.close()
            self.assertEqual(resp.status, 200)
            self.assertIn("ok", body)

    def test_post_and_get_events_with_secret_status_no_leak(self):
        conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=3)
        payload = json.dumps({"actor": "edge-gateway", "action": "ping"})
        conn.request("POST", "/events", body=payload, headers={"Content-Type": "application/json"})
        resp = conn.getresponse()
        raw_post = resp.read().decode()
        conn.close()
        self.assertEqual(resp.status, 201)
        self.assertNotIn("unit-test-signing-key", raw_post)

        conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=3)
        conn.request("GET", "/events")
        resp = conn.getresponse()
        raw_get = resp.read().decode()
        conn.close()
        self.assertEqual(resp.status, 200)
        data = json.loads(raw_get)
        self.assertEqual(data["count"], 1)
        self.assertTrue(data["secret_loaded"])
        self.assertNotIn("unit-test-signing-key", raw_get)

    def test_metrics_endpoint(self):
        conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=3)
        conn.request("GET", "/metrics")
        resp = conn.getresponse()
        body = resp.read().decode()
        conn.close()
        self.assertEqual(resp.status, 200)
        self.assertIn("audit_service_buffered_events", body)


if __name__ == "__main__":
    unittest.main()
