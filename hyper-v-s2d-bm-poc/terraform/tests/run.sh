#!/usr/bin/env bash
#
# Checks for the Terraform in this folder. No credentials needed: the plan
# checks run against a mocked IBM provider.
#   ./tests/run.sh
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

echo "==> terraform fmt -check"
terraform fmt -check -recursive

echo "==> terraform init"
terraform init -backend=false -input=false >/dev/null

echo "==> terraform validate"
terraform validate

echo "==> terraform test (plan with mocked provider)"
terraform test
