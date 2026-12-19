#!/usr/bin/env bash
set -euo pipefail

# Creates the secrets the local platform needs but that must not be in git: the private CA and the
# copies other namespaces read. Existing secrets are left alone, so it is safe to run again.
# Optional mode: "ca" (CA + public CA copies only), "copies" (Grafana DB login copy only), or "all".
mode="${1:-all}"
case "${mode}" in
  all|ca|copies) ;;
  *)
    echo "usage: $0 [all|ca|copies]" >&2
    exit 1
    ;;
esac

CONTEXT="${KUBE_CONTEXT:-$(kubectl config current-context)}"
k() { kubectl --context "${CONTEXT}" "$@"; }
# A failed lookup must exit instead of reading as "missing", or a live CA could be replaced
# (set -e is disabled inside `if has ...`, so exit explicitly on kubectl failure).
has() {
  local out
  if ! out="$(k get secret "$2" -n "$1" --ignore-not-found -o name)"; then
    echo "error: failed to look up secret $1/$2" >&2
    exit 1
  fi
  [[ -n "${out}" ]]
}
ensure_ns() {
  local out
  if ! out="$(k get ns "$1" --ignore-not-found -o name)"; then
    echo "error: failed to look up namespace $1" >&2
    exit 1
  fi
  [[ -n "${out}" ]] || k create ns "$1"
}

k get --raw /readyz >/dev/null
echo "Cluster: ${CONTEXT} (mode: ${mode})"
workdir="$(mktemp -d)"
trap 'rm -rf "${workdir:?}"' EXIT
umask 077

if [[ "${mode}" == "all" || "${mode}" == "ca" ]]; then
  ensure_ns cert-manager
  if has cert-manager root-secret; then
    echo "kept cert-manager/root-secret"
  else
    if ! openssl req -x509 -newkey rsa:4096 -nodes -days 3650 -subj "/CN=My Homelab CA" \
      -addext "basicConstraints=critical,CA:TRUE" -addext "keyUsage=critical,keyCertSign,cRLSign" \
      -keyout "${workdir}/tls.key" -out "${workdir}/tls.crt" 2>"${workdir}/openssl.err"; then
      cat "${workdir}/openssl.err" >&2
      exit 1
    fi
    k create secret tls root-secret -n cert-manager --cert="${workdir}/tls.crt" --key="${workdir}/tls.key"
  fi

  # Public certificate only, for clients that must trust the CA
  k get secret root-secret -n cert-manager -o jsonpath='{.data.tls\.crt}' | base64 -d >"${workdir}/ca.crt"
  if [[ ! -s "${workdir}/ca.crt" ]]; then
    echo "error: cert-manager/root-secret has empty tls.crt" >&2
    exit 1
  fi
  for target in kargo:ca.crt victoria-metrics-k8s-stack:cacert; do
    ns="${target%%:*}"
    ensure_ns "${ns}"
    if has "${ns}" root-secret-cacert; then
      echo "kept ${ns}/root-secret-cacert"
    else
      k create secret generic root-secret-cacert -n "${ns}" --from-file="${target##*:}=${workdir}/ca.crt"
    fi
  done
fi

if [[ "${mode}" == "all" || "${mode}" == "copies" ]]; then
  # Grafana cannot read a Secret in another namespace, so its database login is copied
  ensure_ns victoria-metrics-k8s-stack
  login="grafana.postgres-cluster.credentials.postgresql.acid.zalan.do"
  if has victoria-metrics-k8s-stack "${login}"; then
    echo "kept victoria-metrics-k8s-stack/${login}"
  else
    found=0
    for _ in $(seq 60); do
      if has default "${login}"; then
        found=1
        break
      fi
      sleep 5
    done
    if [[ "${found}" -ne 1 ]]; then
      echo "error: timed out waiting for secret default/${login}" >&2
      exit 1
    fi
    k get secret "${login}" -n default -o json |
      python3 -c 'import json,sys; s=json.load(sys.stdin); print(json.dumps({"apiVersion":"v1","kind":"Secret","type":s["type"],"metadata":{"name":s["metadata"]["name"],"namespace":"victoria-metrics-k8s-stack"},"data":s.get("data",{})}))' |
      k create -f -
  fi
fi
