#!/bin/bash
#
# Run the tests of the full-text search (test/search) against a running DraCor
# API with the test corpus loaded. They only read. Requires uv.
#
# Usage:
#   test/search.sh [API_BASE] [PYTEST_ARGS...]
#
# API_BASE defaults to the test stack (http://localhost:8081/exist/restxq/v1).

API_BASE=http://localhost:8081/exist/restxq/v1
if [ $# -gt 0 ] && [ "${1#-}" = "$1" ]; then
  API_BASE=$1
  shift
fi

TEST_DIR=$(cd "$(dirname "$0")" && pwd)

uvx --with requests pytest "$TEST_DIR/search" \
  --api-base="$API_BASE" \
  -p no:cacheprovider \
  "$@"
