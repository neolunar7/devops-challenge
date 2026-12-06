#!/usr/bin/env bash
# Checks the terraform and helm binaries that the setup actions installed
# against pinned SHA-256 hashes. setup-terraform verifies nothing, and
# setup-helm checks a hash served by the same host as the binary, so a
# swapped download would otherwise run in CI with the deploy identity.
#
#   scripts/verify-tools.sh terraform helm
#
# The hashes are of the linux/amd64 binaries inside the official archives,
# whose own checksums were checked against the vendors' signed release files.
# To bump a version: download the archive, verify it (HashiCorp SHA256SUMS +
# .sig; helm .sha256sum + .asc against helm's KEYS), then hash the binary.
set -euo pipefail

declare -A want=(
  [terraform]=15cc5bba01dbcf61c3c18236014d3a5323f919a484a77be288de5c9835feb9fc # 1.15.7
  [helm]=876242ea89b1fc07692e179d9abdc47028979fb64b20d85448e85193c8b04931      # v4.3.2
)

for tool in "$@"; do
  path=$(command -v "$tool") || { echo "verify-tools: $tool is not installed" >&2; exit 1; }
  got=$(sha256sum "$(readlink -f "$path")" | cut -d' ' -f1)
  if [ "$got" != "${want[$tool]:?no pinned hash for $tool}" ]; then
    echo "verify-tools: $tool at $path has sha256 $got, want ${want[$tool]}" >&2
    exit 1
  fi
  echo "verify-tools: $tool OK ($got)"
done
