#!/usr/bin/env python3
"""Give the cloud-boot-app database the password that is in the secret store.

    bin/set_database_password.py aws
    bin/set_database_password.py gcp

Run it after bin/generate_secrets.py, and again after rotating the cloud-boot-app secret. On GCP it also creates the
login. The password goes from the store to the database API: never printed, on a command line, or in Terraform state.
"""

import json
import sys
import urllib.error
import urllib.parse
import urllib.request

import deployment
import generate_secrets
from generate_secrets import StoreError, checked

SECRET, KEY, LOGIN = "cloud-boot-app", "DATABASE_PASSWORD", "app"
SQLADMIN = "https://sqladmin.googleapis.com/v1/projects"


def set_aws(names, password, runner):
    instance = ["--region", names["region"], "--db-instance-identifier", names["database_instance"]]
    request = {"DBInstanceIdentifier": names["database_instance"], "MasterUserPassword": password, "ApplyImmediately": True}
    checked(runner, ["aws", "rds", "modify-db-instance", "--region", names["region"], "--cli-input-json",
                     "file:///dev/stdin", "--query", "DBInstance.DBInstanceStatus"], json.dumps(request))
    checked(runner, ["aws", "rds", "wait", "db-instance-available", *instance])


def call(method, url, token, body=None):
    request = urllib.request.Request(url, method=method, data=json.dumps(body).encode() if body else None,
                                     headers={"Authorization": f"Bearer {token}", "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(request, timeout=60) as response:
            return json.load(response)
    except urllib.error.HTTPError as error:
        raise StoreError(f"Cloud SQL refused to {method} the login: HTTP {error.code}") from None
    except urllib.error.URLError as error:
        raise StoreError(f"cannot reach Cloud SQL: {error.reason}") from None


def set_gcp(names, password, runner, call=call):
    token = checked(runner, ["gcloud", "auth", "print-access-token"]).strip()
    project = f"{SQLADMIN}/{names['project_id']}"
    users = f"{project}/instances/{names['database_instance']}/users"
    exists = any(user["name"] == LOGIN for user in call("GET", users, token).get("items", []))
    url = f"{users}?{urllib.parse.urlencode({'name': LOGIN})}" if exists else users
    operation = call("PUT" if exists else "POST", url, token, {"name": LOGIN, "password": password})
    checked(runner, ["gcloud", "sql", "operations", "wait", operation["name"], f"--project={names['project_id']}"])


def main(argv, runner=generate_secrets.run):
    if len(argv) != 1 or argv[0] not in deployment.CLOUDS:
        print(__doc__, file=sys.stderr)
        return 2
    try:
        names = deployment.load(argv[0])
        stored = generate_secrets.STORES[argv[0]](runner, names=names).read(SECRET) or {}
        if not stored.get(KEY):
            raise StoreError(f"{SECRET} has no {KEY} yet; run bin/generate_secrets.py {argv[0]} --only {SECRET} first")
        {"aws": set_aws, "gcp": set_gcp}[argv[0]](names, stored[KEY], runner)
    except (StoreError, deployment.DeploymentError) as error:
        print(f"error: {error}", file=sys.stderr)
        return 1
    print(f"set the password of {LOGIN} on {names['database_instance']}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
