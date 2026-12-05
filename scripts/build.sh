#!/usr/bin/env bash
# Lint and compile everything, failing on any compiler or linter warning except API-version age.
# Usage: scripts/build.sh            (needs the Azure CLI; `az bicep install` once)
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build

status=0
check() {
  local log
  log=$("$@" 2>&1) || status=1
  # Every warning fails the build except use-recent-api-versions: some resource types
  # (e.g. diagnosticSettings) have no newer version to move to.
  if grep -E "(Warning|Error)" <<<"$log" | grep -v "use-recent-api-versions"; then
    status=1
  fi
}

for file in infra/main.bicep infra/modules/*.bicep; do
  echo "lint   $file"
  check az bicep lint --file "$file"
done

echo "build  infra/main.bicep"
check az bicep build --file infra/main.bicep --outdir build

for params in infra/*.bicepparam; do
  name=$(basename "$params" .bicepparam)
  echo "params $params"
  check az bicep build-params --file "$params" --outfile "build/${name}.parameters.json"
done

exit $status
