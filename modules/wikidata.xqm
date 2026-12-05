xquery version "3.1";

(:~
 : Module bridging dracor and wikidata.
 :)
module namespace wd = "http://dracor.org/ns/exist/v1/wikidata";

declare namespace tei = "http://www.tei-c.org/ns/1.0";
declare namespace sparqlres = "http://www.w3.org/2005/sparql-results#";
declare namespace hc = "http://expath.org/ns/http-client";

import module namespace config = "http://dracor.org/ns/exist/v1/config" at "config.xqm";
import module namespace dutil = "http://dracor.org/ns/exist/v1/util" at "util.xqm";

declare variable $wd:user-agent := "DraCor API (https://dracor.org) version " ||
  config:expath-descriptor()/@version;

declare variable $wd:sparql-endpoint :=
  "https://query-next.wikidata.org/sparql";

(:~
 : Message from the JSON error response of the query service
 :
 : @param $response Response of hc:send-request
 :)
declare function wd:error-message($response as item()*) as xs:string? {
  let $type := $response[1]//hc:body/@media-type/string()
  return if (starts-with($type, "application/json")) then
    try {
      ($response[2] => util:base64-decode() => parse-json())?message
    } catch * { () }
  else if (starts-with($type, "text/plain")) then
    string($response[2])
  else (
  )
};

(:~
 : Query links to wikipedia articles for given wikidata ID
 :
 : Raises wd:query-failed if the query fails, so that callers can keep
 : previously stored sitelinks.
 :
 : @param $id Wikidata ID (of a play)
 :)
declare function wd:get-sitelinks($id as xs:string) as xs:string* {
  let $sparql := "SELECT ?sitelink WHERE {
      ?sitelink schema:about wd:" ||
    $id ||
    ' .
      FILTER (regex(str(?sitelink), "[.]wikipedia[.]org"))
    }'
  let $url := $wd:sparql-endpoint || "?query=" || xmldb:encode($sparql)
  let $request := <hc:request href="{ $url }" method="get">
    <hc:header name="Accept" value="application/sparql-results+xml" />
    <hc:header name="User-Agent" value="{ $wd:user-agent }" />
  </hc:request>
  let $response := hc:send-request($request)
  let $status := $response[1]/@status/string()
  let $type := $response[1]//hc:body/@media-type/string()
  return if (
    $status = "200" and starts-with($type, "application/sparql-results+xml")
  ) then
    $response[2]//sparqlres:sparql/sparqlres:results/sparqlres:result/sparqlres:binding/sparqlres:uri/text()
  else
    error(
      xs:QName("wd:query-failed"),
      'Failed to query sitelinks for "' ||
        $id ||
        '", status: ' ||
        $status ||
        string-join(wd:error-message($response)!(", " || .))
    )
};

(:~
 : Query author information for author with given wikidata ID
 :
 : @param $id Wikidata ID (of an author)
 :)
declare function wd:get-author-info($id as xs:string, $lang as xs:string*) {
  let $sparql :=
  "
SELECT ?author ?authorLabel ?birthDate ?deathDate ?gender ?genderLabel
  ?birthPlace ?birthPlaceLabel ?birthCoord
  ?deathPlace ?deathPlaceLabel ?deathCoord
  ?img ?gnd
WHERE {
  BIND (wd:" ||
    $id ||
    ' AS ?author)
  ?author wdt:P31 wd:Q5 .
  OPTIONAL { ?author wdt:P569 ?birthDate. }
  OPTIONAL { ?author wdt:P570 ?deathDate. }
  OPTIONAL { ?author wdt:P21 ?gender. }
  OPTIONAL { ?author wdt:P19 ?birthPlace. }
  OPTIONAL { ?author wdt:P20 ?deathPlace. }
  #OPTIONAL { ?birthPlace wdt:P625 ?birthCoord. }
  OPTIONAL { ?author wdt:P18 ?img. }
  SERVICE wikibase:label { bd:serviceParam wikibase:language "' ||
    (
      if ($lang) then (
        $lang
      ) else
        "en"
    ) ||
    '". }
}'

  let $url := $wd:sparql-endpoint || "?query=" || xmldb:encode($sparql)
  let $request := <hc:request href="{ $url }" method="get">
    <hc:header name="Accept" value="application/sparql-results+xml" />
    <hc:header name="User-Agent" value="{ $wd:user-agent }" />
  </hc:request>
  let $response := hc:send-request($request)
  let $status := $response[1]/@status/string()
  let $type := $response[1]//hc:body/@media-type/string()

  return if (
    $status = "200" and starts-with($type, "application/sparql-results+xml")
  ) then
    let $bindings :=
    $response[2]//sparqlres:sparql/sparqlres:results/sparqlres:result/sparqlres:binding
    let $img := $bindings[@name = "img"][1]/sparqlres:uri/string()

    return map:merge(
      (
        map:entry(
          "name",
          $bindings[@name = "authorLabel"][1]/sparqlres:literal/string()
        ),
        map:entry(
          "genderUri",
          $bindings[@name = "gender"][1]/sparqlres:uri/string()
        ),
        map:entry(
          "gender",
          $bindings[@name = "genderLabel"][1]/sparqlres:literal/string()
        ),
        map:entry(
          "birthPlace",
          $bindings[@name = "birthPlaceLabel"][1]/sparqlres:literal/string()
        ),
        map:entry(
          "deathPlace",
          $bindings[@name = "deathPlaceLabel"][1]/sparqlres:literal/string()
        ),
        map:entry(
          "birthDate",
          $bindings[@name = "birthDate"][1]/sparqlres:literal/string()
        ),
        map:entry(
          "deathDate",
          $bindings[@name = "deathDate"][1]/sparqlres:literal/string()
        ),
        if ($img) then
          map:entry("imageUrl", $img)
        else (
        )
      )
    )
  else (
    util:log-system-out(
      'Failed to query author info for "' || $id || '", status: ' || $status
    ),
    map:merge(
      (
        map:entry("error", "Wikidata query failed with status " || $status),
        wd:error-message($response)!map:entry("errorMessage", .)
      )
    )
  )
};

(:~
 : List all plays with ID, title, and Wikidata ID for Mix'n'match
 :)
declare function wd:mixnmatch() {
  (
    "id,name,q&#10;",
    for $tei in collection($config:corpora-root)/tei:TEI[@xml:id]
    let $id := $tei/@xml:id/string()
    let $titles := dutil:get-titles($tei)
    let $q := dutil:get-play-wikidata-id($tei)
    order by $id
    return $id ||
      ',"' ||
      dutil:csv-escape($titles?main) ||
      '",' ||
      $q ||
      "&#10;"
  )
};
