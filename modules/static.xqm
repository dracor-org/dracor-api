xquery version "3.1";

(:~
 : Static API mirror (experiment)
 :
 : Writes the outputs of the GET endpoints of the API to files, so the API
 : can be served by a plain static web server without eXist-db. Every file is
 : fetched from the running API itself over HTTP, so the mirror has the same
 : bytes as the API, apart from the base URL, which is replaced by the base
 : URL the mirror is served under.
 :
 : The files are written below the target directory at the path of the
 : target base URL plus the API path, with the extension of the content type
 : (`.json`, `.xml`, `.csv`, `.txt`, `.yaml`), since a path can be both a
 : resource and the parent of others (`/corpora/ger` and
 : `/corpora/ger/plays/...`). A request with a query string goes to a file
 : with `@` and the query string appended to the path (e.g.
 : `corpora@include=metrics.json`). Variants by `Accept` header get the
 : extension of their content type (`characters.json`, `characters.csv`).
 : static/nginx.conf serves this layout. Redirects for `/id/{id}` are written
 : as nginx map files to the `nginx` directory of the target directory.
 :
 : Writing files requires DBA rights (eXist-db file module).
 :
 : Usage (as admin):
 :
 :   import module namespace static = "http://dracor.org/ns/exist/v1/static"
 :     at "/db/apps/dracor-v1/modules/static.xqm";
 :   static:generate("/static-out", "https://dracor.org/api/v1")
 :)
module namespace static = "http://dracor.org/ns/exist/v1/static";

import module namespace config = "http://dracor.org/ns/exist/v1/config" at "config.xqm";
import module namespace dutil = "http://dracor.org/ns/exist/v1/util" at "util.xqm";
import module namespace queue = "http://dracor.org/ns/exist/v1/queue" at "queue.xqm";
import module namespace hc = "http://expath.org/ns/http-client";
import module namespace file = "http://exist-db.org/xquery/file";

declare namespace tei = "http://www.tei-c.org/ns/1.0";

(: the API of this eXist-db instance, as seen from inside :)
declare variable $static:default-source := "http://localhost:8080/exist/restxq/v1";

declare variable $static:default-base := "https://dracor.org/api/v1";

(: file extension by media type :)
declare variable $static:extensions := map {
  "application/json": "json",
  "application/xml": "xml",
  "text/xml": "xml",
  "application/rdf+xml": "xml",
  "text/csv": "csv",
  "text/plain": "txt",
  "application/yaml": "yaml"
};

declare variable $static:sexes := ("FEMALE", "MALE", "UNKNOWN");

(:~
 : Generate the mirror of all corpora for the default base URL
 :
 : @param $dir Target directory in the file system
 :)
declare function static:generate($dir as xs:string) as map(*) {
  static:generate($dir, $static:default-base, map {})
};

(:~
 : Generate the mirror of all corpora
 :
 : @param $dir Target directory in the file system
 : @param $base API base URL the mirror is served under
 :)
declare function static:generate(
  $dir as xs:string,
  $base as xs:string
) as map(*) {
  static:generate($dir, $base, map {})
};

(:~
 : Generate the mirror
 :
 : Options:
 :  - corpora: names of the corpora to generate (default: all); the global
 :    resources (`/corpora`, `/characters` etc.) are always generated and
 :    reflect all corpora in the database
 :  - source: API base URL to fetch from (default: this instance)
 :  - wikidata: whether to snapshot `/wikidata/author/{id}` for the authors
 :    and editors of the plays (default: true)
 :  - force: generate even if sync jobs are pending (default: false)
 :
 : @param $dir Target directory in the file system
 : @param $base API base URL the mirror is served under
 : @param $options Map of options
 : @return report
 :)
declare function static:generate(
  $dir as xs:string,
  $base as xs:string,
  $options as map(*)
) as map(*) {
  let $start := util:system-dateTime()
  let $pending := queue:pending()
  return if ($pending > 0 and not($options?force)) then
    error(
      xs:QName("static:pending"),
      $pending || " sync jobs pending, derived data is incomplete"
    )
  else
    let $ctx := static:context($dir, $base, $options)
    let $names := if (exists($options?corpora)) then
      $options?corpora
    else
      for $c in dutil:corpora()
      let $name := dutil:get-corpus-info($c)?name
      order by $name
      return $name
    let $corpora := for $name in $names return static:generate-corpus($ctx, $name)
    let $global := static:generate-global($ctx)
    let $results := ($corpora?results, $global)
    let $report := map {
      "base": $ctx?base,
      "source": $ctx?source,
      "sourceBase": $ctx?from-base,
      "started": string($start),
      "seconds": static:seconds($start),
      "files": count($results[?status = 200]),
      "bytes": sum($results?bytes),
      "corpora": array {
        for $c in $corpora
        return map {
          "name": $c?name,
          "plays": $c?plays,
          "files": count($c?results[?status = 200]),
          "seconds": $c?seconds
        }
      },
      "byEndpoint": static:by-endpoint($results),
      "notStored": array {
        for $r in $results[?status != 200]
        return map {"path": $r?path, "status": $r?status}
      }
    }
    let $_ := static:write-text(
      $ctx?dir || "/report.json",
      serialize($report, map {"method": "json", "indent": true()})
    )
    return $report
};

(:~
 : Build the context for a run
 :)
declare function static:context(
  $dir as xs:string,
  $base as xs:string,
  $options as map(*)
) as map(*) {
  let $base := replace($base, "/+$", "")
  let $dir := replace($dir, "/+$", "")
  return map {
    "dir": $dir,
    "base": $base,
    "base-path": replace($base, "^https?://[^/]+", ""),
    "origin": static:origin($base),
    "from-base": $config:api-base,
    "from-origin": $config:api-origin,
    "source": replace(($options?source, $static:default-source)[1], "/+$", ""),
    "wikidata": not($options?wikidata = false())
  }
};

declare function static:origin($url as xs:string) as xs:string {
  replace($url, "^(https?://[^/]+).*$", "$1")
};

declare function static:seconds($start as xs:dateTime) as xs:decimal {
  round(
    (util:system-dateTime() - $start) div xs:dayTimeDuration("PT0.001S")
  ) div 1000
};

(:~
 : Generate the resources not belonging to a corpus
 :
 : `/corpora` lists all corpora in the database, and `/characters` and
 : `/character/{id}` cover all of them, too.
 :)
declare function static:generate-global($ctx as map(*)) as map(*)* {
  let $results := (
    static:fetch($ctx, map {"path": "", "accept": "application/json"}),
    static:fetch($ctx, map {"path": "/info", "accept": "application/json"}),
    static:fetch($ctx, map {"path": "/corpora", "accept": "application/json"}),
    static:fetch(
      $ctx,
      map {
        "path": "/corpora",
        "query": "include=metrics",
        "accept": "application/json"
      }
    ),
    static:fetch($ctx, map {"path": "/openapi", "accept": "application/json"}),
    static:fetch(
      $ctx,
      map {"path": "/openapi.yaml", "accept": "application/yaml"}
    ),
    static:fetch($ctx, map {"path": "/resources", "accept": "application/xml"}),
    static:fetch(
      $ctx,
      map {"path": "/characters", "accept": "application/json", "keep": true()}
    )
  )
  let $characters := $results[?path = "/characters"]?body
  let $ids := if (exists($characters)) then
    distinct-values(
      parse-json(util:binary-to-string($characters, "UTF-8"))?*?wikidataId
    )
  else (
  )
  return (
    for $r in $results return map:remove($r, "body"),
    for $id in $ids
    return static:fetch(
      $ctx,
      map {"path": "/character/" || $id, "accept": "application/json"}
    )
  )
};

(:~
 : Generate the resources of a corpus and its plays
 :)
declare function static:generate-corpus(
  $ctx as map(*),
  $corpusname as xs:string
) as map(*) {
  let $start := util:system-dateTime()
  let $collection := $config:corpora-root || "/" || $corpusname
  let $plays :=
    for $p in xmldb:get-child-collections($collection)
    where doc-available($collection || "/" || $p || "/tei.xml")
    order by $p
    return $p
  let $log := util:log-system-out(
    "static: generating corpus " || $corpusname || " (" || count($plays) ||
    " plays)"
  )
  let $c := "/corpora/" || $corpusname
  let $corpus-results := (
    static:fetch($ctx, map {"path": $c, "accept": "application/json"}),
    static:fetch($ctx, map {"path": $c || "/metadata", "accept": "application/json"}),
    static:fetch($ctx, map {"path": $c || "/metadata", "accept": "text/csv"}),
    static:fetch($ctx, map {"path": $c || "/metadata/csv", "accept": "text/csv"})
  )
  let $play-results :=
    for $p in $plays
    return static:generate-play($ctx, $corpusname, $p)
  let $authors := if ($ctx?wikidata) then
    for $id in distinct-values($play-results?wikidata-ids)
    order by $id
    return static:fetch(
      $ctx,
      map {"path": "/wikidata/author/" || $id, "accept": "application/json"}
    )
  else (
  )
  let $ids := static:write-id-maps($ctx, $corpusname)
  return map {
    "name": $corpusname,
    "plays": count($plays),
    "results": ($corpus-results, $play-results?results, $authors),
    "seconds": static:seconds($start)
  }
};

(:~
 : Generate the resources of a play
 :
 : @return map with the results and the Wikidata IDs of authors and editors
 :)
declare function static:generate-play(
  $ctx as map(*),
  $corpusname as xs:string,
  $playname as xs:string
) as map(*) {
  let $p := "/corpora/" || $corpusname || "/plays/" || $playname
  let $info := static:fetch(
    $ctx,
    map {"path": $p, "accept": "application/json", "keep": true()}
  )
  let $json := if (exists($info?body)) then
    parse-json(util:binary-to-string($info?body, "UTF-8"))
  else (
  )
  let $results := (
    map:remove($info, "body"),
    for $spec in (
      map {"path": $p || "/metrics", "accept": "application/json"},
      map {"path": $p || "/tei", "accept": "application/xml"},
      map {"path": $p || "/txt", "accept": "text/plain"},
      map {"path": $p || "/rdf", "accept": "application/xml"},
      map {"path": $p || "/networkdata/csv", "accept": "text/csv"},
      map {"path": $p || "/networkdata/gexf"},
      map {"path": $p || "/networkdata/graphml"},
      (: 404 unless the play has relations :)
      map {"path": $p || "/relations/csv", "accept": "text/csv"},
      map {"path": $p || "/relations/gexf"},
      map {"path": $p || "/relations/graphml"},
      map {"path": $p || "/characters", "accept": "application/json"},
      map {"path": $p || "/characters", "accept": "text/csv"},
      map {"path": $p || "/characters/csv", "accept": "text/csv"},
      map {"path": $p || "/spoken-text", "accept": "text/plain"},
      for $sex in $static:sexes
      return map {
        "path": $p || "/spoken-text",
        "query": "sex=" || $sex,
        "accept": "text/plain"
      },
      map {
        "path": $p || "/spoken-text-by-character",
        "accept": "application/json"
      },
      map {"path": $p || "/spoken-text-by-character", "accept": "text/csv"},
      map {"path": $p || "/stage-directions", "accept": "text/plain"},
      map {
        "path": $p || "/stage-directions-with-speakers",
        "accept": "text/plain"
      }
    )
    return static:fetch($ctx, $spec)
  )
  return map {
    "results": $results,
    "wikidata-ids": (
      ($json?authors?*, $json?editors?*)?refs?*[?type = "wikidata"]?ref
    )
  }
};

(:~
 : Fetch a resource from the API and store it
 :
 : The spec map has the API path relative to the base (`path`) and optionally
 : a query string (`query`) and an `Accept` header value (`accept`). With
 : `keep` the result includes the body as received (before rewriting).
 :
 : @return map with path, status, file, bytes, milliseconds and endpoint
 :)
declare function static:fetch($ctx as map(*), $spec as map(*)) as map(*) {
  let $start := util:system-dateTime()
  let $url := $ctx?source || $spec?path || $spec?query!("?" || .)
  let $request :=
    <hc:request
      href="{ $url }"
      method="get"
      override-media-type="application/octet-stream"
    >
      {
        $spec?accept!<hc:header name="Accept" value="{ . }" />
      }
    </hc:request>
  let $response := try {
    hc:send-request($request)
  } catch * {
    (:
     : the http client fails on an error response without a content type
     : (e.g. a 404 of relations/csv), so ask for the status only
     :)
    try {
      hc:send-request(
        <hc:request href="{ $url }" method="get" status-only="true">
          {
            $spec?accept!<hc:header name="Accept" value="{ . }" />
          }
        </hc:request>
      )[1]
    } catch * {
      util:log-system-out("static: " || $url || ": " || $err:description)
    }
  }
  let $status := xs:integer(($response[1]/@status, 0)[1])
  (: the body is a stream that can only be read once, so materialise it :)
  let $body := xs:base64Binary(string(($response[2], xs:base64Binary(""))[1]))
  let $type := lower-case(
    normalize-space(
      substring-before(
        ($response[1]/hc:header[@name = "content-type"]/@value || ";"),
        ";"
      )
    )
  )
  let $ext := ($static:extensions($type), "bin")[1]
  let $file := static:file-path($ctx, $spec, $ext)
  let $stored := if ($status = 200) then
    static:store($ctx, $file, $body)
  else (
  )
  return map:merge(
    (
      map {
        "path": $spec?path || $spec?query!("?" || .),
        "endpoint": static:endpoint($spec),
        "status": $status,
        "milliseconds": static:seconds($start) * 1000
      },
      if ($status = 200) then
        map {"file": $file, "bytes": $stored}
      else (
      ),
      if ($spec?keep and $status = 200) then
        map {"body": $body}
      else (
      )
    )
  )
};

(:~
 : The file path for a resource
 :
 : A path that already ends with the extension (`/openapi.yaml`) gets none.
 :)
declare function static:file-path(
  $ctx as map(*),
  $spec as map(*),
  $ext as xs:string
) as xs:string {
  let $path := $ctx?base-path || $spec?path || $spec?query!("@" || .)
  return $ctx?dir ||
    $path ||
    (if (ends-with($path, "." || $ext)) then "" else "." || $ext)
};

(:~
 : Path pattern of the endpoint of a resource, to aggregate timings
 :)
declare function static:endpoint($spec as map(*)) as xs:string {
  let $path := replace(
    replace(
      replace(
        replace($spec?path, "^/corpora/[^/]+/plays/[^/]+", "/corpora/{c}/plays/{p}"),
        "^/corpora/[^/]+", "/corpora/{c}"
      ),
      "^/character/.+$", "/character/{id}"
    ),
    "^/wikidata/author/.+$", "/wikidata/author/{id}"
  )
  return ($path[.], "/")[1] ||
    (if ($spec?query) then "?" || replace($spec?query, "=.*$", "=") else "") ||
    $spec?accept!(" [" || . || "]")
};

declare function static:by-endpoint($results as map(*)*) as map(*) {
  map:merge(
    for $r in $results
    group by $e := $r?endpoint
    return map:entry(
      $e,
      map {
        "requests": count($r),
        "stored": count($r[?status = 200]),
        "seconds": round(sum($r?milliseconds)) div 1000
      }
    )
  )
};

(:~
 : Store a body, replacing the base URL of this instance with the target one
 :
 : Every resource of the API is text, so the body is decoded as UTF-8 for the
 : replacement. Landing pages of plays use the origin of the base URL. Bodies
 : are written as received if the base URL is the same.
 :
 : @return number of bytes written
 :)
declare function static:store(
  $ctx as map(*),
  $file as xs:string,
  $body as xs:base64Binary
) as xs:integer {
  let $data := if ($ctx?from-base = $ctx?base) then
    $body
  else
    let $text := util:binary-to-string($body, "UTF-8")
    let $text := replace($text, $ctx?from-base, $ctx?base, "q")
    let $text := if ($ctx?from-origin = $ctx?origin) then
      $text
    else
      replace($text, $ctx?from-origin || "/", $ctx?origin || "/", "q")
    return xs:base64Binary(string(util:string-to-binary($text, "UTF-8")))
  let $size := string-length(string(xs:hexBinary($data))) idiv 2
  let $_ := static:write-binary($file, $data)
  return $size
};

declare function static:write-binary(
  $file as xs:string,
  $data as xs:base64Binary
) {
  let $dir := replace($file, "/[^/]+$", "")
  let $mkdir := if (file:is-directory($dir)) then () else file:mkdirs($dir)
  let $ok := file:serialize-binary($data, $file)
  return if ($ok) then
    ()
  else
    error(xs:QName("static:write"), "cannot write " || $file)
};

declare function static:write-text($file as xs:string, $text as xs:string) {
  static:write-binary($file, util:string-to-binary($text, "UTF-8"))
};

(:~
 : Write nginx map files for resolving the DraCor IDs of a corpus
 :
 : `nginx/id-api-{corpus}.map` maps each ID to the API URL of the play,
 : `nginx/id-page-{corpus}.map` to its page on the website, the targets of
 : the redirects of `/id/{id}` (see dutil:id-to-url).
 :)
declare function static:write-id-maps(
  $ctx as map(*),
  $corpusname as xs:string
) {
  let $plays :=
    for $tei in collection($config:corpora-root || "/" || $corpusname)//tei:TEI
    let $id := dutil:get-dracor-id($tei)
    let $paths := dutil:filepaths(base-uri($tei))
    where $id
    order by $id
    return map {"id": $id, "play": $paths?playname}
  let $api := for $p in $plays
    return $p?id || " " || $ctx?base || "/corpora/" || $corpusname ||
      "/plays/" || $p?play || ";&#10;"
  let $page := for $p in $plays
    return $p?id || " " || $ctx?origin || "/" || $corpusname || "/" ||
      $p?play || ";&#10;"
  return (
    static:write-text(
      $ctx?dir || "/nginx/id-api-" || $corpusname || ".map",
      string-join($api)
    ),
    static:write-text(
      $ctx?dir || "/nginx/id-page-" || $corpusname || ".map",
      string-join($page)
    )
  )
};
