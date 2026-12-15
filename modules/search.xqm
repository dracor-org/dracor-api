xquery version "3.1";

(:~
 : Full-text search in speeches and stage directions.
 :
 : Uses the Lucene index on `tei:sp` and `tei:stage` defined in `data.xconf`.
 : A hit is a speech or stage direction matching the query, with every
 : occurrence of the query in it as keyword in context. It names the play, its
 : corpus state (commit) and licence, the speaker, and the DTS CitableUnit
 : containing the hit, with links into the DTS endpoints.
 :
 : Hits are counted and paged as speeches and stage directions, not as
 : occurrences: counting occurrences means expanding every matching element,
 : which takes about 3 ms each (34 s for "liebe" in GerDraCor), while counting
 : the elements takes the index lookup only.
 :
 : Adapted from the search modules of the ELTeC and EcoCor APIs.
 :)
module namespace search = "http://dracor.org/ns/exist/v1/search";

declare namespace rest = "http://exquery.org/ns/restxq";
declare namespace http = "http://expath.org/ns/http-client";
declare namespace output = "http://www.w3.org/2010/xslt-xquery-serialization";
declare namespace tei = "http://www.tei-c.org/ns/1.0";
declare namespace exist = "http://exist.sourceforge.net/NS/exist";
declare namespace math = "http://www.w3.org/2005/xpath-functions/math";

import module namespace config = "http://dracor.org/ns/exist/v1/config" at "config.xqm";
import module namespace dutil = "http://dracor.org/ns/exist/v1/util" at "util.xqm";
import module namespace ddts = "http://dracor.org/ns/exist/v1/dts" at "dts.xqm";
import module namespace kwic = "http://exist-db.org/xquery/kwic";

declare variable $search:default-limit := 20;

declare variable $search:max-limit := 100;

(: characters of context on either side of an occurrence :)
declare variable $search:kwic-width := 60;

declare variable $search:types := ("sp", "stage");

declare variable $search:sexes := ("FEMALE", "MALE", "UNKNOWN");

declare variable $search:facets := (
  "corpus", "play", "author", "year", "decade", "type", "sex", "speaker"
);

declare variable $search:default-facet-limit := 100;

declare variable $search:max-facet-limit := 1000;

(: hits and speeches or stage directions in scope looked at for collocations :)
declare variable $search:collocation-sample := 300;

declare variable $search:background-sample := 600;

(: least number of occurrences near the query for a collocate :)
declare variable $search:collocation-min := 3;

declare variable $search:max-collocates := 100;

(:~
 : Error response with a JSON body.
 :)
declare %private function search:error(
  $status as xs:integer,
  $message as xs:string
) as item()+ {
  <rest:response><http:response status="{ $status }" /></rest:response>,
  map {"error": $message}
};

(:~
 : Return the first non-empty value of a query parameter.
 :)
declare %private function search:param($values as xs:string*) as xs:string? {
  $values[normalize-space(.)][1]!normalize-space(.)
};

(:~
 : Return the TEI documents to search: those of a play, a corpus or all
 : corpora.
 :
 : @param $corpus Corpus name
 : @param $play Play name (with $corpus) or DraCor ID
 :)
declare %private function search:scope(
  $corpus as xs:string?,
  $play as xs:string?
) as element(tei:TEI)* {
  if ($play and $corpus) then
    dutil:get-doc($corpus, $play)/tei:TEI
  else if ($play) then
    dutil:get-play-by-id($play)
  else if ($corpus) then
    collection($config:corpora-root || "/" || $corpus)/tei:TEI
  else
    collection($config:corpora-root)/tei:TEI
};

(:~
 : Return the persons or groups a speech is attributed to.
 :)
declare %private function search:speakers(
  $sp as element(tei:sp)?
) as element()* {
  for $ref in tokenize(normalize-space($sp/@who), "\s+")[starts-with(., "#")]
  return id(substring($ref, 2), $sp)
};

(:~
 : Return the plays in scope that pass the filters on play metadata: author
 : and title (case-insensitive substrings) and normalized year.
 :)
declare %private function search:plays($f as map(*)) as element(tei:TEI)* {
  let $author := $f?author!lower-case(.)
  let $title := $f?title!lower-case(.)
  let $from := $f?yearFrom!xs:integer(.)
  let $to := $f?yearTo!xs:integer(.)
  return if (empty(($author, $title, $from, $to))) then
    $f?scope
  else
    for $tei in $f?scope
    where empty($author) or
      (
        some
          $name in
          dutil:get-authors($tei)?name satisfies
          contains(lower-case($name), $author)
      )
    where empty($title) or
      contains(lower-case(dutil:get-titles($tei)?main), $title)
    let $year := if (exists(($from, $to))) then
      dutil:get-normalized-year($tei)
    else (
    )
    where (empty($from) or $year ge $from) and (empty($to) or $year le $to)
    return $tei
};

(:~
 : Whether a speech is by a speaker of the sex and matching the speaker
 : filter (ID or case-insensitive substring of the name).
 :)
declare %private function search:speaker-match(
  $sp as element(tei:sp)?,
  $sex as xs:string?,
  $speaker as xs:string?
) as xs:boolean {
  let $persons := search:speakers($sp)
  return (empty($sex) or $persons/@sex = $sex) and
    (
      empty($speaker) or
        (
          some
            $person in
            $persons satisfies
            $person/@xml:id = $speaker or
              contains(
                lower-case(search:person-name($person, $sp)),
                lower-case($speaker)
              )
        )
    )
};

(:~
 : Return the name of a person or group, falling back to the speaker label.
 :)
declare %private function search:person-name(
  $person as element(),
  $sp as element(tei:sp)?
) as xs:string {
  normalize-space(
    ($person/(tei:persName | tei:name)[1], $sp/tei:speaker, $person/@xml:id)[1]
  )
};

(:~
 : Return the speeches and stage directions matching the query and the
 : filters, in document order. With the speaker filters (sex, speaker) only
 : speeches of matching speakers and the stage directions inside them.
 :)
declare %private function search:units($f as map(*)) as element()* {
  let $plays := search:plays($f)
  let $sp := if ($f?type = "stage") then (
  ) else
    $plays//tei:sp[ft:query(., $f?q)]
  let $stage := if ($f?type = "sp") then (
  ) else
    $plays//tei:stage[ft:query(., $f?q)]
  let $units := $sp | $stage
  return if (exists(($f?sex, $f?speaker))) then
    $units[search:speaker-match(
      ancestor-or-self::tei:sp[1],
      $f?sex,
      $f?speaker
    )]
  else
    $units
};

(:~
 : Return the text of a node of an expanded unit for the keyword in context,
 : leaving out speaker labels and notes, and, in speeches, stage directions,
 : which are not indexed with the speech.
 :)
declare %private function search:kwic-text(
  $node as node(),
  $mode as xs:string
) as text()? {
  if (
    $node/ancestor::tei:speaker or
      $node/ancestor::tei:note or
      $node/ancestor::tei:stage[ancestor::tei:sp]
  ) then (
  ) else
    $node
};

(:~
 : Return the occurrences in a unit, each with its keyword in context.
 :
 : The occurrences are those highlighted by eXist-db. As it doesn't highlight
 : the words of proximity queries (`"liebe tod"~5`) unless they are adjacent,
 : the words of the query are looked up in the text of a unit without
 : highlighted matches.
 :)
declare %private function search:occurrences(
  $unit as element(),
  $q as xs:string
) as map(*)* {
  let $expanded := util:expand($unit, "highlight-matches=elements")
  let $config := <config width="{ $search:kwic-width }" />
  let $matches := $expanded//exist:match
  return if ($matches) then
    for $match in $matches
    let $summary := kwic:get-summary(
      $expanded,
      $match,
      $config,
      search:kwic-text#2
    )
    return map {
      "left": normalize-space($summary/*[@class = "previous"]),
      "match": normalize-space($summary/*[@class = "hi"]),
      "right": normalize-space($summary/*[@class = "following"])
    }
  else
    search:find-terms($unit, $q)
};

(:~
 : Return the words of a Lucene query as regular expressions matching a whole
 : lower-case word, leaving out operators, boosts and proximity distances.
 :)
declare %private function search:query-terms($q as xs:string) as xs:string* {
  let $plain := replace($q, "[~^][0-9.]*", " ")
  for $term in tokenize($plain, '[\s"()+\-!:\[\]{}]+')[.]
  where not($term = ("AND", "OR", "NOT", "TO"))
  let $escaped := replace(lower-case($term), "([.\\|^$])", "\\$1")
  return "^" || replace(replace($escaped, "\?", "."), "\*", ".*") || "$"
};

(:~
 : Find the words of a query in the text of a unit, as keywords in context.
 :)
declare %private function search:find-terms(
  $unit as element(),
  $q as xs:string
) as map(*)* {
  let $text := normalize-space(
    string-join($unit//text()[search:kwic-text(., "")], " ")
  )
  let $terms := search:query-terms($q)
  let $tokens := analyze-string($text, "[\p{L}\p{N}]+")/*
  for $token at $i in $tokens
  where $token/self::fn:match and
    (some $term in $terms satisfies matches(lower-case($token), $term))
  let $left := string-join(subsequence($tokens, 1, $i - 1))
  let $right := string-join(subsequence($tokens, $i + 1))
  return map {
    "left":
      normalize-space(
        substring($left, string-length($left) - $search:kwic-width + 1)
      ),
    "match": string($token),
    "right": normalize-space(substring($right, 1, $search:kwic-width))
  }
};

(:~
 : Return the information on a play shared by its hits.
 :)
declare %private function search:play-info($tei as element(tei:TEI)) as map(*) {
  let $paths := dutil:filepaths(base-uri($tei))
  let $id := dutil:get-dracor-id($tei)
  let $licence := $tei/tei:teiHeader//tei:publicationStmt//tei:licence
  let $commit := doc($paths?files?git)/git/sha/string()
  return map:merge(
    (
      map {
        "corpus": $paths?corpusname,
        "play": $paths?playname,
        "id": $id,
        "uri": dutil:play-uri($id),
        "title": dutil:get-titles($tei)?main,
        "authors":
          array
            {
              for $author in dutil:get-authors($tei)
              let $wikidata := $author?refs?*[?type = "wikidata"]?ref
              return map:merge(
                (
                  map {"name": $author?name},
                  if ($wikidata) then
                    map {"wikidataId": $wikidata[1]}
                  else (
                  )
                )
              )
            }
      },
      dutil:get-normalized-year($tei)!map {"yearNormalized": .},
      $commit[.]!map {"commit": .},
      $licence[1]!map {"licence": normalize-space(.)},
      $licence[1]/@target!map {"licenceUrl": string(.)}
    )
  )
};

(:~
 : Return the information on a unit shared by its occurrences.
 :)
declare %private function search:unit-info(
  $unit as element(),
  $uri as xs:string
) as map(*) {
  let $citable := ddts:citable-unit-of($unit)
  let $ref := ddts:ref($citable)
  let $sp := $unit/ancestor-or-self::tei:sp[1]
  let $resource := "resource=" ||
    encode-for-uri($uri) ||
    "&amp;ref=" ||
    encode-for-uri($ref)
  return map:merge(
    (
      map {
        "type": local-name($unit),
        "ref": $ref,
        "citeType": ddts:cite-type($citable),
        "segments":
          array
            {
              for $div in $unit/ancestor::tei:div
              return map:merge(
                (
                  map {"type": (string($div/@type)[.], "div")[1]},
                  $div/tei:head[1]!map {"head": normalize-space(.)}
                )
              )
            },
        "navigation": $config:api-base || "/dts/navigation?" || $resource,
        "document": $config:api-base || "/dts/document?" || $resource
      },
      if ($sp) then
        map {
          "speakers":
            array
              {
                let $persons := search:speakers($sp)
                return if ($persons) then
                  for $person in $persons
                  return map:merge(
                    (
                      map {
                        "id": string($person/@xml:id),
                        "name": search:person-name($person, $sp)
                      },
                      $person/@sex[.]!map {"sex": string(.)}
                    )
                  )
                else
                  $sp/tei:speaker[1]!map {"name": normalize-space(.)}
              }
        }
      else (
      )
    )
  )
};

(:~
 : Return the hits of a page: one for each speech or stage direction, with
 : all occurrences of the query in it.
 :)
declare %private function search:page(
  $units as element()*,
  $q as xs:string
) as map(*)* {
  let $play-infos := map:merge(
    for $tei in $units/ancestor::tei:TEI
    return map:entry(base-uri($tei), search:play-info($tei))
  )
  for $unit in $units
  let $play := $play-infos(base-uri($unit))
  return map:merge(
    (
      $play,
      search:unit-info($unit, $play?uri),
      map {"kwic": array { search:occurrences($unit, $q) }}
    )
  )
};

(:~
 : Return the state of the corpora with hits.
 :)
declare %private function search:corpora($units as element()*) as array(*) {
  array
    {
      for $name in
        distinct-values($units/root()!dutil:filepaths(base-uri(.))?corpusname)
      let $info := dutil:get-corpus-info-by-name($name)
      return map:merge(
        (
          map {"name": $name, "uri": dutil:corpus-uri($name)},
          $info?commit!map {"commit": .},
          $info?licence!map {"licence": .},
          $info?licenceUrl!map {"licenceUrl": .}
        )
      )
    }
};

(:~
 : Return the information on the plays in scope needed for aggregations.
 :
 : @param $type Count the words of speeches (`sp`), stage directions (`stage`)
 : or both (empty)
 :)
declare %private function search:play-facts(
  $tei as element(tei:TEI),
  $type as xs:string?
) as map(*) {
  let $collection := util:collection-name($tei)
  let $paths := dutil:filepaths(base-uri($tei))
  let $metrics := doc($collection || "/metrics.xml")/metrics
  let $words := (
    if ($type = "stage") then (
    ) else
      $metrics/sp,
    if ($type = "sp") then (
    ) else
      $metrics/stage
  )[. castable as xs:integer]!xs:integer(.)
  return map {
    "collection": $collection,
    "corpus": $paths?corpusname,
    "play": $paths?playname,
    "id": dutil:get-dracor-id($tei),
    "title": dutil:get-titles($tei)?main,
    "authors": array { dutil:get-authors($tei)?name },
    "year": dutil:get-normalized-year($tei),
    "words":
      if (exists($words)) then
        sum($words)
      else (
      )
  }
};

(:~
 : Return the keys a play is counted under for a facet on play metadata.
 :)
declare %private function search:play-keys(
  $facts as map(*),
  $facet as xs:string
) as xs:string* {
  switch ($facet)
    case "corpus" return
      $facts?corpus
    case "play" return
      $facts?id
    case "author" return
      if (array:size($facts?authors) > 0) then
        $facts?authors?*
      else
        ""
    case "year" return
      $facts?year!string(.)
    case "decade" return
      $facts?year!string(. idiv 10 * 10)
    default return
      ()
};

(:~
 : Count the hits by a facet on play metadata (corpus, play, author, year,
 : decade), with the number of words of all plays in scope with that value.
 :)
declare %private function search:play-facet(
  $f as map(*),
  $units as element()*,
  $facet as xs:string
) as map(*)* {
  let $hits := map:merge(
    for $unit in $units
    group by $collection := util:collection-name($unit)
    return map:entry($collection, count($unit))
  )
  let $all :=
    for $tei in search:plays($f)
    return search:play-facts($tei, $f?type)
  (: a FLWOR expression of its own, as group by turns the variables bound
     before it into sequences :)
  return for $facts in $all
    for $key in search:play-keys($facts, $facet)
    group by $key
    let $count := sum(
      for $fact in $facts
      return ($hits($fact?collection), 0)[1]
    )
    let $words := sum($facts?words)
    where $count > 0 or $facet = ("year", "decade")
    let $first := $facts[1]
    return map:merge(
      (
        map {"value": $key, "hits": $count},
        if (exists($facts?words)) then
          map {"words": $words}
        else (
        ),
        switch ($facet)
          case "corpus" return
            map {"label": (dutil:get-corpus-info-by-name($key)?title, $key)[1]}
          case "play" return
            map {
              "label": $first?title,
              "corpus": $first?corpus,
              "play": $first?play,
              "authors": $first?authors,
              "yearNormalized": $first?year
            }
          case "author" return
            map {
              "label":
                if ($key) then
                  $key
                else
                  "Anonymous"
            }
          case "decade" return
            map {"label": $key || "s"}
          default return
            map {"label": $key}
      )
    )
};

(:~
 : Count the hits by a facet on the units themselves: type, sex of the
 : speakers, speaker.
 :)
declare %private function search:unit-facet(
  $units as element()*,
  $facet as xs:string
) as map(*)* {
  if ($facet = "type") then
    for $unit in $units
    group by $key := local-name($unit)
    return map {
      "value": $key,
      "label":
        if ($key = "sp") then
          "Speeches"
        else
          "Stage directions",
      "hits": count($unit)
    }
  else if ($facet = "sex") then
    for $unit in $units
    let $sp := $unit/ancestor-or-self::tei:sp[1]
    let $sexes := distinct-values(search:speakers($sp)/@sex)
    for $key in
      (
        if (exists($sexes)) then
          $sexes
        else
          ""
      )
    group by $key
    return map {
      "value": $key,
      "label":
        if ($key) then
          $key
        else
          "Not specified",
      "hits": count($unit)
    }
  else
    for $unit in $units
    let $sp := $unit/ancestor-or-self::tei:sp[1]
    for $person in search:speakers($sp)[@xml:id]
    group by $key := util:collection-name($unit) || "#" || $person/@xml:id
    let $first := $person[1]
    let $tei := $first/ancestor::tei:TEI
    let $paths := dutil:filepaths(base-uri($tei))
    return map:merge(
      (
        map {
          "value": string($first/@xml:id),
          "label": search:person-name($first, ()),
          "hits": count($unit),
          "corpus": $paths?corpusname,
          "play": $paths?playname,
          "id": dutil:get-dracor-id($tei),
          "title": dutil:get-titles($tei)?main
        },
        $first/@sex[.]!map {"sex": string(.)}
      )
    )
};

(:~
 : Return a sample of at most $size items spread evenly over a sequence.
 :)
declare %private function search:sample(
  $items as item()*,
  $size as xs:integer
) as item()* {
  let $step := max((1, count($items) idiv $size))
  return $items[(position() - 1) mod $step = 0][position() le $size]
};

(:~
 : Return the lower-case words of a speech or stage direction, leaving out
 : speaker labels, notes and, in speeches, stage directions.
 :)
declare %private function search:words($unit as element()) as xs:string* {
  let $text := if ($unit/self::tei:sp) then
    string-join(
      $unit/(* except (tei:speaker, tei:stage, tei:note))!string(.),
      " "
    )
  else
    string($unit)
  return tokenize(lower-case($text), "[^\p{L}\p{N}]+")[.]
};

(:~
 : Return the words within $window words of the words of the query in a
 : sample of the hits, with their frequency, compared with their frequency in
 : a sample of all speeches and stage directions in scope (log-likelihood).
 :)
declare %private function search:collocates(
  $f as map(*),
  $units as element()*,
  $window as xs:integer
) as map(*) {
  let $terms := search:query-terms($f?q)
  let $is-term := function ($word as xs:string) as xs:boolean {
    some $term in $terms satisfies matches($word, $term)
  }
  let $sample := search:sample($units, $search:collocation-sample)
  let $near :=
    for $unit in $sample
    let $words := search:words($unit)
    let $hits :=
      for $word at $i in $words
      where $is-term($word)
      return $i
    let $positions := distinct-values(
      for $hit in $hits
      return ($hit - $window to $hit + $window)
    )[. ge 1 and . le count($words)][not(. = $hits)]
    for $i in $positions
    return $words[$i]
  let $plays := search:plays($f)
  let $all := (
    if ($f?type = "stage") then (
    ) else
      $plays//tei:sp,
    if ($f?type = "sp") then (
    ) else
      $plays//tei:stage
  )
  let $background :=
    for $unit in search:sample($all, $search:background-sample)
    return search:words($unit)
  let $background-freq := map:merge(
    for $token in $background
    group by $word := $token
    return map:entry($word, count($token))
  )
  let $n1 := count($near)
  let $n2 := count($background)
  let $collocates :=
    for $token in $near
    group by $word := $token
    let $a := count($token)
    let $b := ($background-freq($word), 0)[1]
    let $e1 := $n1 * ($a + $b) div ($n1 + $n2)
    let $e2 := $n2 * ($a + $b) div ($n1 + $n2)
    where $a ge $search:collocation-min and $a > $e1 and not($is-term($word))
    (: in eXist-db 6.4 `2 * (x + y)` with x from math:log comes out wrong,
       so the terms are bound to variables first :)
    let $t1 := $a * math:log($a div $e1)
    let $t2 := if ($b > 0) then
      $b * math:log($b div $e2)
    else
      0
    let $sum := $t1 + $t2
    let $g2 := $sum * 2
    order by $g2 descending
    return map {
      "word": $word,
      "count": $a,
      "score": round-half-to-even(xs:decimal($g2), 2)
    }
  return map {
    "sampledHits": count($sample),
    "window": $window,
    "collocates": array { subsequence($collocates, 1, $search:max-collocates) }
  }
};

(:~
 : Validate the parameters shared by the search endpoints. Returns a map with
 : the key `error` (status and message) or the filters, the documents in scope
 : included.
 :)
declare %private function search:filters($params as map(*)) as map(*) {
  let $q := search:param($params?q)
  let $corpus := search:param($params?corpus)
  let $play := search:param($params?play)
  (: an empty value of these is invalid, not missing :)
  let $type := $params?type[1]!normalize-space(.)
  let $sex := $params?sex[1]!normalize-space(.)!upper-case(.)
  let $year-from := $params?yearFrom[1]!normalize-space(.)
  let $year-to := $params?yearTo[1]!normalize-space(.)
  let $author := search:param($params?author)
  let $title := search:param($params?title)
  let $speaker := search:param($params?speaker)
  return if (not($q)) then
    map {"error": (400, "Parameter 'q' is required.")}
  else if (exists($type) and not($type = $search:types)) then
    map {"error": (400, "Parameter 'type' must be 'sp' or 'stage'.")}
  else if (exists($sex) and not($sex = $search:sexes)) then
    map {"error": (400, "Parameter 'sex' must be FEMALE, MALE or UNKNOWN.")}
  else if (exists($year-from) and not($year-from castable as xs:integer)) then
    map {"error": (400, "Parameter 'yearFrom' must be a year.")}
  else if (exists($year-to) and not($year-to castable as xs:integer)) then
    map {"error": (400, "Parameter 'yearTo' must be a year.")}
  else if ($corpus and not(dutil:get-corpus($corpus))) then
    map {"error": (404, "No such corpus: " || $corpus)}
  (: play names and IDs are ASCII; others would make invalid paths :)
  else if ($play and not(matches($play, "^[A-Za-z0-9_.\-]+$"))) then
    map {"error": (404, "No such play: " || $play)}
  else
    let $scope := search:scope($corpus, $play)
    return if ($play and empty($scope)) then
      map {"error": (404, "No such play: " || $play)}
    else
      map {
        "q": $q,
        "corpus": $corpus,
        "play": $play,
        "type": $type,
        "sex": $sex,
        "author": $author,
        "title": $title,
        "yearFrom": $year-from,
        "yearTo": $year-to,
        "speaker": $speaker,
        "scope": $scope
      }
};

(:~
 : Return the filters as given in the request, for the response.
 :)
declare %private function search:query($f as map(*)) as map(*) {
  map:merge(
    for $key in
      (
        "q",
        "corpus",
        "play",
        "type",
        "sex",
        "author",
        "title",
        "yearFrom",
        "yearTo",
        "speaker"
      )
    where exists($f($key))
    return map:entry(
      $key,
      if ($key = ("yearFrom", "yearTo")) then
        xs:integer($f($key))
      else
        $f($key)
    )
  )
};

(:~
 : Validate an integer parameter. Returns an error message or the value.
 :)
declare %private function search:integer(
  $values as xs:string*,
  $name as xs:string,
  $min as xs:integer,
  $max as xs:integer?,
  $default as xs:integer
) as item() {
  let $value := $values[1]!normalize-space(.)
  return if (empty($value)) then
    $default
  else if (
    $value castable as xs:integer and
      xs:integer($value) ge $min and
      (empty($max) or xs:integer($value) le $max)
  ) then
    xs:integer($value)
  else if (exists($max)) then
    "Parameter '" ||
      $name ||
      "' must be an integer from " ||
      $min ||
      " to " ||
      $max ||
      "."
  else
    "Parameter '" || $name || "' must be a non-negative integer."
};

(:~
 : Validate the filters and the endpoint's own parameters, find the hits and
 : build the response with $respond, which gets the filters, the hits and the
 : endpoint's parameters. Invalid Lucene queries give a 400 response.
 :)
declare %private function search:respond(
  $params as map(*),
  $integers as map(*),
  $respond as function (map(*), element()*, map(*)) as item()*
) as item()* {
  let $f := search:filters($params)
  let $invalid := $integers?*[. instance of xs:string][1]
  return if (map:contains($f, "error")) then
    search:error($f?error[1], $f?error[2])
  else if ($invalid) then
    search:error(400, $invalid)
  else
    try { $respond($f, search:units($f), $integers) } catch * {
      if (contains($err:description, "Lucene query")) then
        search:error(
          400,
          "Invalid query: " ||
            replace(
              $err:description,
              "^.*?(Syntax error.*?)( \[at line.*)?$",
              "$1",
              "s"
            )
        )
      else
        error($err:code, $err:description, $err:value)
    }
};

(:~
 : Full-text search
 :
 : @param $q Lucene query
 : @param $corpus Name of a corpus to search
 : @param $play Name of a play of $corpus, or DraCor ID of a play
 : @param $type `sp` for speeches or `stage` for stage directions only
 : @param $sex Sex of the speaker
 : @param $author Part of an author's name
 : @param $title Part of the title
 : @param $yearFrom Earliest normalized year
 : @param $yearTo Latest normalized year
 : @param $speaker ID or part of the name of the speaker
 : @param $limit Number of hits to return
 : @param $offset Number of hits to skip
 : @result JSON object
 :)
declare
  %rest:GET
  %rest:path("/v1/search")
  %rest:query-param("q", "{$q}")
  %rest:query-param("corpus", "{$corpus}")
  %rest:query-param("play", "{$play}")
  %rest:query-param("type", "{$type}")
  %rest:query-param("sex", "{$sex}")
  %rest:query-param("author", "{$author}")
  %rest:query-param("title", "{$title}")
  %rest:query-param("yearFrom", "{$yearFrom}")
  %rest:query-param("yearTo", "{$yearTo}")
  %rest:query-param("speaker", "{$speaker}")
  %rest:query-param("limit", "{$limit}")
  %rest:query-param("offset", "{$offset}")
  %rest:produces("application/json")
  %output:media-type("application/json")
  %output:method("json")
function search:search(
  $q as xs:string*,
  $corpus as xs:string*,
  $play as xs:string*,
  $type as xs:string*,
  $sex as xs:string*,
  $author as xs:string*,
  $title as xs:string*,
  $yearFrom as xs:string*,
  $yearTo as xs:string*,
  $speaker as xs:string*,
  $limit as xs:string*,
  $offset as xs:string*
) as item()+ {
  search:respond(
    map {
      "q": $q,
      "corpus": $corpus,
      "play": $play,
      "type": $type,
      "sex": $sex,
      "author": $author,
      "title": $title,
      "yearFrom": $yearFrom,
      "yearTo": $yearTo,
      "speaker": $speaker
    },
    map {
      "limit":
        search:integer(
          $limit,
          "limit",
          1,
          $search:max-limit,
          $search:default-limit
        ),
      "offset": search:integer($offset, "offset", 0, (), 0)
    },
    function ($f, $units, $p) {
      let $plays := $units/root()/tei:TEI
      return map {
        "query": search:query($f),
        "totalHits": count($units),
        "plays": count($plays),
        "authors": count(distinct-values($plays!dutil:get-authors(.)?name)),
        "offset": $p?offset,
        "limit": $p?limit,
        "corpora": search:corpora($units),
        "hits":
          array
            { search:page(subsequence($units, $p?offset + 1, $p?limit), $f?q) }
      }
    }
  )
};

(:~
 : Number of hits by corpus, play, author, year, decade, type, sex or speaker
 :
 : The parameters of the search, and:
 :
 : @param $facet What to count the hits by
 : @param $limit Number of values to return (all years and decades are)
 : @result JSON object
 :)
declare
  %rest:GET
  %rest:path("/v1/search/facets")
  %rest:query-param("q", "{$q}")
  %rest:query-param("corpus", "{$corpus}")
  %rest:query-param("play", "{$play}")
  %rest:query-param("type", "{$type}")
  %rest:query-param("sex", "{$sex}")
  %rest:query-param("author", "{$author}")
  %rest:query-param("title", "{$title}")
  %rest:query-param("yearFrom", "{$yearFrom}")
  %rest:query-param("yearTo", "{$yearTo}")
  %rest:query-param("speaker", "{$speaker}")
  %rest:query-param("facet", "{$facet}")
  %rest:query-param("limit", "{$limit}")
  %rest:produces("application/json")
  %output:media-type("application/json")
  %output:method("json")
function search:facets(
  $q as xs:string*,
  $corpus as xs:string*,
  $play as xs:string*,
  $type as xs:string*,
  $sex as xs:string*,
  $author as xs:string*,
  $title as xs:string*,
  $yearFrom as xs:string*,
  $yearTo as xs:string*,
  $speaker as xs:string*,
  $facet as xs:string*,
  $limit as xs:string*
) as item()+ {
  let $facet := $facet[1]!normalize-space(.)
  return if (not($facet = $search:facets)) then
    search:error(
      400,
      "Parameter 'facet' must be one of " ||
        string-join($search:facets, ", ") ||
        "."
    )
  else
    search:respond(
      map {
        "q": $q,
        "corpus": $corpus,
        "play": $play,
        "type": $type,
        "sex": $sex,
        "author": $author,
        "title": $title,
        "yearFrom": $yearFrom,
        "yearTo": $yearTo,
        "speaker": $speaker
      },
      map {
        "limit":
          search:integer(
            $limit,
            "limit",
            1,
            $search:max-facet-limit,
            $search:default-facet-limit
          )
      },
      function ($f, $units, $p) {
        let $values := if ($facet = ("type", "sex", "speaker")) then
          search:unit-facet($units, $facet)
        else
          search:play-facet($f, $units, $facet)
        let $sorted := if ($facet = ("year", "decade")) then
          for $value in $values
          order by xs:integer($value?value)
          return $value
        else
          let $ordered :=
            for $value in $values
            order by $value?hits descending, $value?label
            return $value
          return subsequence($ordered, 1, $p?limit)
        return map {
          "query": search:query($f),
          "facet": $facet,
          "totalHits": count($units),
          "values": array { $sorted }
        }
      }
    )
};

(:~
 : Words occurring near the words of the query
 :
 : Looks at an even sample of the hits and compares the words near the words
 : of the query with an even sample of all speeches and stage directions in
 : scope. The parameters of the search, and:
 :
 : @param $window Number of words on either side of the words of the query
 : @result JSON object
 :)
declare
  %rest:GET
  %rest:path("/v1/search/collocations")
  %rest:query-param("q", "{$q}")
  %rest:query-param("corpus", "{$corpus}")
  %rest:query-param("play", "{$play}")
  %rest:query-param("type", "{$type}")
  %rest:query-param("sex", "{$sex}")
  %rest:query-param("author", "{$author}")
  %rest:query-param("title", "{$title}")
  %rest:query-param("yearFrom", "{$yearFrom}")
  %rest:query-param("yearTo", "{$yearTo}")
  %rest:query-param("speaker", "{$speaker}")
  %rest:query-param("window", "{$window}")
  %rest:produces("application/json")
  %output:media-type("application/json")
  %output:method("json")
function search:collocations(
  $q as xs:string*,
  $corpus as xs:string*,
  $play as xs:string*,
  $type as xs:string*,
  $sex as xs:string*,
  $author as xs:string*,
  $title as xs:string*,
  $yearFrom as xs:string*,
  $yearTo as xs:string*,
  $speaker as xs:string*,
  $window as xs:string*
) as item()+ {
  search:respond(
    map {
      "q": $q,
      "corpus": $corpus,
      "play": $play,
      "type": $type,
      "sex": $sex,
      "author": $author,
      "title": $title,
      "yearFrom": $yearFrom,
      "yearTo": $yearTo,
      "speaker": $speaker
    },
    map {"window": search:integer($window, "window", 1, 10, 5)},
    function ($f, $units, $p) {
      map:merge(
        (
          map {"query": search:query($f), "totalHits": count($units)},
          search:collocates($f, $units, $p?window)
        )
      )
    }
  )
};
