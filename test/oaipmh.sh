#!/bin/bash
#
# Smoke tests for the OAI-PMH endpoint against a running DraCor API. The
# tests are read-only, so they can also be run against staging or production.
# At least one corpus must be loaded. Requires curl and xmllint.
#
# Usage:
#   test/oaipmh.sh [API_BASE]
#
# API_BASE defaults to the dev stack (http://localhost:8088/api/v1).

API_BASE=${1:-http://localhost:8088/api/v1}
OAI="$API_BASE/oai"
failures=0
tests=0

# request QUERY [METHOD] [CURL_OPTION...]
#   Sends QUERY as query string (GET) or form body (POST) to the endpoint.
request() {
  local query=$1 method=${2:-GET}
  shift 2
  if [ "$method" = POST ]; then
    curl -s "$@" -X POST -H 'Content-Type: application/x-www-form-urlencoded' \
      --data "$query" "$OAI"
  else
    curl -s "$@" "$OAI?$query"
  fi
}

# check DESCRIPTION QUERY EXPECTED_XPATH [METHOD]
#   QUERY is the query string (or form body for POST); the response must be
#   well-formed and EXPECTED_XPATH must select something (evaluated with the
#   default OAI namespace removed).
check() {
  local desc=$1 query=$2 expr=$3 method=${4:-GET}
  local body
  tests=$((tests + 1))
  body=$(request "$query" "$method")
  if ! echo "$body" | xmllint --noout - 2>/dev/null; then
    echo "FAIL $desc: response is not well-formed XML"
    failures=$((failures + 1))
    return
  fi
  local result
  result=$(echo "$body" \
    | sed 's/ xmlns="http:\/\/www.openarchives.org\/OAI\/2.0\/"//' \
    | xmllint --xpath "$expr" - 2>/dev/null)
  if [ -n "$result" ]; then
    echo "ok   $desc"
  else
    echo "FAIL $desc: no match for $expr"
    failures=$((failures + 1))
  fi
}

# check_no_store DESCRIPTION [METHOD]
#   The response to Identify must have a Cache-Control header with no-store.
#   This is for caches outside the server; nginx ignores the header.
check_no_store() {
  local desc=$1 method=${2:-GET}
  tests=$((tests + 1))
  if request verb=Identify "$method" -o /dev/null -D - \
    | grep -qi '^cache-control:.*no-store'; then
    echo "ok   $desc"
  else
    echo "FAIL $desc: no Cache-Control: no-store header"
    failures=$((failures + 1))
  fi
}

# response_date
#   Prints the responseDate of a GET Identify response.
response_date() {
  request verb=Identify GET \
    | sed 's/ xmlns="http:\/\/www.openarchives.org\/OAI\/2.0\/"//' \
    | xmllint --xpath 'string(/OAI-PMH/responseDate)' - 2>/dev/null
}

# check_fresh DESCRIPTION
#   Two Identify requests a second apart must have different responseDates,
#   i.e. neither came from a cache (such as the nginx proxy cache in front of
#   the API on the servers).
check_fresh() {
  local desc=$1
  local first second
  tests=$((tests + 1))
  first=$(response_date)
  sleep 1
  second=$(response_date)
  if [ -n "$first" ] && [ "$first" != "$second" ]; then
    echo "ok   $desc"
  else
    echo "FAIL $desc: responseDate '$first', then '$second'"
    failures=$((failures + 1))
  fi
}

identifier=$(curl -s "$OAI?verb=ListIdentifiers&metadataPrefix=oai_dc" \
  | sed 's/ xmlns="http:\/\/www.openarchives.org\/OAI\/2.0\/"//' \
  | xmllint --xpath 'string(//header[1]/identifier)' - 2>/dev/null)

if [ -z "$identifier" ]; then
  echo "No records found at $OAI (is a corpus loaded?)"
  exit 1
fi
echo "Using identifier $identifier"

check "Identify" "verb=Identify" \
  "/OAI-PMH/Identify[protocolVersion='2.0' and deletedRecord and granularity='YYYY-MM-DDThh:mm:ssZ']"
check "Identify (POST)" "verb=Identify" "/OAI-PMH/Identify" POST
check_fresh "responseDate is current"
check_no_store "not cacheable"
check_no_store "not cacheable (POST)" POST
check "ListMetadataFormats" "verb=ListMetadataFormats" \
  "/OAI-PMH/ListMetadataFormats[metadataFormat/metadataPrefix='oai_dc' and metadataFormat/metadataPrefix='cmdi']"
check "ListMetadataFormats for identifier" \
  "verb=ListMetadataFormats&identifier=$identifier" \
  "/OAI-PMH/ListMetadataFormats/metadataFormat"
check "ListSets" "verb=ListSets" "/OAI-PMH/error[@code='noSetHierarchy']"
check "ListIdentifiers" "verb=ListIdentifiers&metadataPrefix=oai_dc" \
  "/OAI-PMH/ListIdentifiers/header/datestamp"
check "ListRecords oai_dc" "verb=ListRecords&metadataPrefix=oai_dc" \
  "/OAI-PMH/ListRecords/record/metadata/*[local-name()='dc']"
check "ListRecords cmdi" "verb=ListRecords&metadataPrefix=cmdi" \
  "/OAI-PMH/ListRecords/record/metadata/*[local-name()='CMD']"
check "oai_dc records have an ISO 639-3 language" \
  "verb=ListRecords&metadataPrefix=oai_dc" \
  "/OAI-PMH/ListRecords[not(record[not(.//*[local-name()='language'][string-length()=3])])]"
check "cmdi records have an ISO 639-3 language" \
  "verb=ListRecords&metadataPrefix=cmdi" \
  "/OAI-PMH/ListRecords[not(record[not(.//*[local-name()='iso-639-3-code'][string-length()=3])])]"
check "GetRecord oai_dc" \
  "verb=GetRecord&metadataPrefix=oai_dc&identifier=$identifier" \
  "/OAI-PMH/GetRecord/record[header/identifier='$identifier']"
check "GetRecord cmdi" \
  "verb=GetRecord&metadataPrefix=cmdi&identifier=$identifier" \
  "/OAI-PMH/GetRecord/record/metadata/*[local-name()='CMD']"
check "GetRecord (POST)" \
  "verb=GetRecord&metadataPrefix=oai_dc&identifier=$identifier" \
  "/OAI-PMH/GetRecord/record" POST
check "from/until including all" \
  "verb=ListIdentifiers&metadataPrefix=oai_dc&from=2000-01-01&until=2999-12-31" \
  "/OAI-PMH/ListIdentifiers/header"
check "from in the future" \
  "verb=ListIdentifiers&metadataPrefix=oai_dc&from=2999-01-01T00:00:00Z" \
  "/OAI-PMH/error[@code='noRecordsMatch']"

# errors
check "missing verb" "" "/OAI-PMH/error[@code='badVerb']"
check "illegal verb" "verb=Foo" "/OAI-PMH/error[@code='badVerb']"
check "repeated verb" "verb=Identify&verb=Identify" \
  "/OAI-PMH/error[@code='badVerb']"
check "repeated argument" \
  "verb=ListRecords&metadataPrefix=oai_dc&metadataPrefix=cmdi" \
  "/OAI-PMH/error[@code='badArgument']"
check "empty from" "verb=ListRecords&metadataPrefix=oai_dc&from=" \
  "/OAI-PMH/error[@code='badArgument']"
check "empty set" "verb=ListRecords&metadataPrefix=oai_dc&set=" \
  "/OAI-PMH/error[@code='noSetHierarchy']"
check "empty resumptionToken" "verb=ListRecords&resumptionToken=" \
  "/OAI-PMH/error[@code='badResumptionToken']"
check "empty identifier" "verb=ListMetadataFormats&identifier=" \
  "/OAI-PMH/error[@code='idDoesNotExist']"
check "illegal argument" "verb=Identify&identifier=x" \
  "/OAI-PMH/error[@code='badArgument']"
check "missing metadataPrefix" "verb=ListRecords" \
  "/OAI-PMH/error[@code='badArgument']"
check "unknown metadataPrefix" "verb=ListRecords&metadataPrefix=foo" \
  "/OAI-PMH/error[@code='cannotDisseminateFormat']"
check "invalid date" "verb=ListRecords&metadataPrefix=oai_dc&from=2020-13-01" \
  "/OAI-PMH/error[@code='badArgument']"
check "mixed granularity" \
  "verb=ListRecords&metadataPrefix=oai_dc&from=2020-01-01&until=2021-01-01T00:00:00Z" \
  "/OAI-PMH/error[@code='badArgument']"
check "set" "verb=ListRecords&metadataPrefix=oai_dc&set=foo" \
  "/OAI-PMH/error[@code='noSetHierarchy']"
check "resumptionToken" "verb=ListRecords&resumptionToken=foo" \
  "/OAI-PMH/error[@code='badResumptionToken']"
check "unknown identifier" \
  "verb=GetRecord&metadataPrefix=oai_dc&identifier=oai:example.org:foo" \
  "/OAI-PMH/error[@code='idDoesNotExist']"
check "GetRecord without identifier" "verb=GetRecord&metadataPrefix=oai_dc" \
  "/OAI-PMH/error[@code='badArgument']"
check "error response has no request attributes" "verb=Foo" \
  "/OAI-PMH/request[not(@*)]"

echo
echo "$((tests - failures))/$tests passed"
[ $failures -eq 0 ]
