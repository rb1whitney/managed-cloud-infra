"""Runs beside the Envoy sidecar: `serve` answers requests, `probe` attacks and calls the peer over
mutual TLS, `access` swaps this pod's cluster token for access to the other cloud. Stdlib only."""

import base64
import datetime
import hashlib
import hmac
import http.server
import json
import os
import socket
import ssl
import sys
import urllib.error
import urllib.parse
import urllib.request

CERTS = "/certs"
TOKEN = "/tokens/peer"


def serve():
    class Handler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            # Envoy replaces this header with the identity it verified, so a caller cannot forge it
            caller = self.headers.get("x-forwarded-client-cert", "")
            body = json.dumps({"side": os.environ["SIDE"], "caller": caller}).encode()
            self.send_response(200)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, *_):
            pass

    # Loopback only: the sidecar is the sole way in
    http.server.ThreadingHTTPServer(("127.0.0.1", 8080), Handler).serve_forever()


def via_sidecar(port):
    request = urllib.request.Request(
        f"http://127.0.0.1:{port}/", headers={"x-forwarded-client-cert": "URI=spiffe://forged"}
    )
    try:
        with urllib.request.urlopen(request, timeout=10) as reply:
            return {"outcome": "http", "status": reply.status, "body": reply.read().decode()[:500]}
    except urllib.error.HTTPError as exc:
        return {"outcome": "http", "status": exc.code, "body": exc.read().decode("utf-8", "replace")[:500]}
    except OSError as exc:
        return {"outcome": "sidecar-unreachable", "error": repr(exc)}


def direct(host, port, credential):
    """Skips our sidecar. A failed connect is kept apart from a refusal by the peer."""
    context = None
    if credential != "plaintext":
        # Outside the try below: a broken certificate of our own must not look like a refusal
        context = ssl.create_default_context(cafile=f"{CERTS}/ca.crt")
        context.check_hostname = False  # identities are URIs; Envoy checks them, not host names
        if credential != "none":
            context.load_cert_chain(f"{CERTS}/{credential}.crt", f"{CERTS}/{credential}.key")
    try:
        sock = socket.create_connection((host, port), timeout=5)
    except OSError as exc:
        return {"outcome": "unreachable", "error": repr(exc)}
    try:
        if context:
            sock = context.wrap_socket(sock)
        sock.sendall(b"GET / HTTP/1.1\r\nHost: peer\r\nConnection: close\r\n\r\n")
        # With TLS 1.3 a refused client certificate only shows up on the first read
        data = sock.recv(4096)
    except socket.timeout:
        return {"outcome": "timeout"}
    except ssl.SSLError as exc:
        # Only an alert is the peer's own verdict on the certificate
        return {"outcome": "refused" if "ALERT" in (exc.reason or "") else "dropped", "error": repr(exc)}
    except (ConnectionResetError, BrokenPipeError) as exc:
        return {"outcome": "dropped" if context else "refused", "error": repr(exc)}
    finally:
        sock.close()
    if not data:
        return {"outcome": "dropped" if context else "refused", "error": "closed without a reply"}
    status = data.split(b" ", 2)[1] if data.startswith(b"HTTP/") else b"0"
    return {"outcome": "http", "status": int(status)}


def probe(host, port):
    results = {"sidecar": via_sidecar(9000), "wrong-server-identity": via_sidecar(9001)}
    for credential in ("own", "none", "rogue-ca", "wrong-identity", "expired", "plaintext"):
        results[credential] = direct(host, port, credential)
    print(json.dumps(results))


class Denied(Exception):
    pass


# Both clouds also answer 400 for a missing secret, throttling or a broken trust, which prove nothing
DENIAL_CODES = {"AccessDenied", "AccessDeniedException", "InvalidIdentityToken", "invalid_grant", "unauthorized_client"}


def error_code(body):
    """The error code in an AWS JSON, AWS STS or Google STS reply, or None."""
    try:
        reply = json.loads(body)
    except ValueError:
        return None
    if not isinstance(reply, dict):
        return None
    error = reply.get("Error") or reply.get("error")
    code = error.get("Code") if isinstance(error, dict) else error
    return str(code or reply.get("__type", "")).rsplit("#", 1)[-1]


def call(url, body, headers):
    """Raises Denied only when the service itself answered no; a network failure stays an OSError."""
    request = urllib.request.Request(url, data=body, headers=headers)
    try:
        with urllib.request.urlopen(request, timeout=10) as reply:
            data = reply.read()
            return json.loads(data) if "json" in reply.headers.get("Content-Type", "") else data.decode()
    except urllib.error.HTTPError as exc:
        body = exc.read().decode("utf-8", "replace")
        text = body[:300]
        if exc.code in (401, 403) or (exc.code == 400 and error_code(body) in DENIAL_CODES):
            raise Denied(f"{exc.code} {text}") from exc
        raise OSError(f"{exc.code} {text}") from exc


def sign_aws(credentials, region, service, method, headers, body, stamp):
    """AWS Signature Version 4 for a request to the path /."""
    names = ";".join(sorted(headers))
    canonical = "\n".join([
        method, "/", "", *(f"{name}:{headers[name]}" for name in sorted(headers)), "", names,
        hashlib.sha256(body).hexdigest(),
    ])
    scope = f"{stamp[:8]}/{region}/{service}/aws4_request"
    text = "\n".join(["AWS4-HMAC-SHA256", stamp, scope, hashlib.sha256(canonical.encode()).hexdigest()])
    key = f"AWS4{credentials['SecretAccessKey']}".encode()
    for part in (stamp[:8], region, service, "aws4_request"):
        key = hmac.new(key, part.encode(), hashlib.sha256).digest()
    signature = hmac.new(key, text.encode(), hashlib.sha256).hexdigest()
    return (f"AWS4-HMAC-SHA256 Credential={credentials['AccessKeyId']}/{scope}, "
            f"SignedHeaders={names}, Signature={signature}")


def login_aws(facts, token):
    query = urllib.parse.urlencode({
        "Action": "AssumeRoleWithWebIdentity", "Version": "2011-06-15", "RoleArn": facts["role_arn"],
        "RoleSessionName": "xcloud-mtls", "DurationSeconds": "900", "WebIdentityToken": token,
    }).encode()
    reply = call(f"https://sts.{facts['region']}.amazonaws.com/", query, {"Accept": "application/json"})
    return reply["AssumeRoleWithWebIdentityResponse"]["AssumeRoleWithWebIdentityResult"]["Credentials"]


def read_aws(facts, credentials, secret=None):
    secret = secret or facts["secret"]
    host = f"secretsmanager.{facts['region']}.amazonaws.com"
    body = json.dumps({"SecretId": secret}).encode()
    stamp = datetime.datetime.now(datetime.timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    headers = {"content-type": "application/x-amz-json-1.1", "host": host, "x-amz-date": stamp,
               "x-amz-security-token": credentials["SessionToken"],
               "x-amz-target": "secretsmanager.GetSecretValue"}
    signature = sign_aws(credentials, facts["region"], "secretsmanager", "POST", headers, body, stamp)
    return call(f"https://{host}/", body, {**headers, "Authorization": signature})["SecretString"]


def login_gcp(facts, token):
    body = json.dumps({
        "grantType": "urn:ietf:params:oauth:grant-type:token-exchange",
        "audience": f"//iam.googleapis.com/{facts['provider']}",
        "scope": "https://www.googleapis.com/auth/cloud-platform",
        "requestedTokenType": "urn:ietf:params:oauth:token-type:access_token",
        "subjectTokenType": "urn:ietf:params:oauth:token-type:jwt", "subjectToken": token,
    }).encode()
    return call("https://sts.googleapis.com/v1/token", body, {"Content-Type": "application/json"})["access_token"]


def read_gcp(facts, credentials, secret=None):
    allow = {"Authorization": f"Bearer {credentials}"}
    if not secret:
        return call(f"https://storage.googleapis.com/storage/v1/b/{facts['bucket']}/o/marker?alt=media", None, allow)
    url = (f"https://secretmanager.googleapis.com/v1/projects/{facts['project_id']}"
           f"/secrets/{secret}/versions/latest:access")
    reply = call(url, None, allow)
    return base64.b64decode(reply["payload"]["data"]).decode()


def attempt(facts, token, forbidden=None):
    """Reads the marker, or `forbidden`: a real secret this identity must not reach."""
    login, read = (login_aws, read_aws) if "role_arn" in facts else (login_gcp, read_gcp)
    stage = "login"
    try:
        credentials = login(facts, token)
        stage = "read"
        value = read(facts, credentials, forbidden)
    except Denied as exc:
        return {"outcome": "denied", "stage": stage, "error": str(exc)}
    except (OSError, ValueError, KeyError) as exc:
        return {"outcome": "error", "stage": stage, "error": repr(exc)}
    # Never print a secret that should have been out of reach
    return {"outcome": "read", "value": "(withheld)" if forbidden else value}


def access(facts, bad_tokens):
    with open(TOKEN) as handle:
        own = handle.read().strip()
    results = {"keyless-read": attempt(facts, own),
               "forbidden-secret": attempt(facts, own, facts["forbidden_secret"])}
    for name, token in bad_tokens.items():
        results[name] = attempt(facts, token)
    print(json.dumps(results))


if __name__ == "__main__":
    if sys.argv[1] == "serve":
        serve()
    elif sys.argv[1] == "probe":
        probe(sys.argv[2], int(sys.argv[3]))
    else:
        # Tokens arrive on stdin so they never show up in a process list
        request = json.load(sys.stdin)
        access(request["facts"], request["bad_tokens"])
