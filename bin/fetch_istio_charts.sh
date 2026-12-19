#!/usr/bin/env bash
set -euo pipefail

# Puts the Istio charts where workspaces/local expects them. The public chart bucket
# (istio-release.storage.googleapis.com) started refusing anonymous downloads in 2026-12;
# the GitHub release carries the same charts.
VERSION="1.30.8"
SHA256="8b2a76ccc436ca4ebef674c6b3f9525b480a08a9d5d94a1a298cff7169e37afe"

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
charts_dir="${root}/workspaces/local/.charts"
dest="${charts_dir}/istio-${VERSION}"
stamp="${charts_dir}/istio-${VERSION}.sha256"

required_charts=(
  "base/Chart.yaml"
  "istio-cni/Chart.yaml"
  "istio-control/istio-discovery/Chart.yaml"
  "gateway/Chart.yaml"
)

verify_extracted() {
  local dir="$1"
  local rel
  for rel in "${required_charts[@]}"; do
    if [[ ! -f "${dir}/${rel}" ]]; then
      return 1
    fi
  done
  [[ -f "${stamp}" ]] || return 1
  [[ "$(head -n 1 "${stamp}")" == "# tarball-sha256: ${SHA256}" ]] || return 1
  # Verify every extracted file against the checksums recorded from the verified tarball
  (cd "${charts_dir}" && tail -n +2 "${stamp}" | sha256sum -c - >/dev/null 2>&1)
}

if verify_extracted "${dest}"; then
  echo "Verified existing charts: ${dest}"
  exit 0
fi

workdir="$(mktemp -d)"
trap 'rm -rf "${workdir:?}"' EXIT

curl -fsSL -o "${workdir}/istio.tar.gz" \
  "https://github.com/istio/istio/releases/download/${VERSION}/istio-${VERSION}-linux-amd64.tar.gz"
echo "${SHA256}  ${workdir}/istio.tar.gz" | sha256sum -c -

staged="${workdir}/istio-${VERSION}"
mkdir -p "${staged}"
tar -xzf "${workdir}/istio.tar.gz" -C "${staged}" --strip-components=3 "istio-${VERSION}/manifests/charts"

for rel in "${required_charts[@]}"; do
  if [[ ! -f "${staged}/${rel}" ]]; then
    echo "Missing required chart after extraction: ${rel}" >&2
    exit 1
  fi
done

new_stamp="${workdir}/istio-${VERSION}.sha256"
{
  echo "# tarball-sha256: ${SHA256}"
  (cd "${workdir}" && find "istio-${VERSION}" -type f | LC_ALL=C sort | xargs sha256sum)
} > "${new_stamp}"

mkdir -p "${charts_dir}"
if [[ -e "${dest}" ]]; then
  backup="${workdir}/previous"
  mv "${dest}" "${backup}"
  if ! mv "${staged}" "${dest}"; then
    mv "${backup}" "${dest}"
    exit 1
  fi
else
  mv "${staged}" "${dest}"
fi
mv "${new_stamp}" "${stamp}"

echo "Charts verified and installed: ${dest}"
