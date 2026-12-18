xquery version "3.1";

(:~
 : Module providing utility functions for dracor.
 :)
module namespace dutil = "http://dracor.org/ns/exist/v1/util";

declare namespace tei = "http://www.tei-c.org/ns/1.0";
declare namespace json = "http://www.w3.org/2013/XSL/json";
declare namespace transform = "http://exist-db.org/xquery/transform";

import module namespace functx = "http://www.functx.com";
import module namespace config = "http://dracor.org/ns/exist/v1/config" at "config.xqm";

(:~
 : Provide map of files and paths related to a play.
 :
 : @param $url DB URL to play TEI document
 : @return map(*)
 :)
declare function dutil:filepaths($url as xs:string) as map(*) {
  let $segments := tokenize($url, "/")
  let $corpusname := $segments[last() - 2]
  let $playname := $segments[last() - 1]
  let $filename := $segments[last()]
  return dutil:filepaths($corpusname, $playname, $filename)
};

(:~
 : Provide map of files and paths related to a play.
 :
 : @param $corpusname
 : @param $playname
 : @return map(*)
 :)
declare function dutil:filepaths(
  $corpusname as xs:string,
  $playname as xs:string
) as map(*) {
  dutil:filepaths($corpusname, $playname, "tei.xml")
};

(:~
 : Provide map of files and paths related to a play.
 :
 : @param $corpusname
 : @param $playname
 : @param $filename
 : @return map(*)
 :)
declare function dutil:filepaths(
  $corpusname as xs:string,
  $playname as xs:string,
  $filename as xs:string
) as map(*) {
  let $playpath := $config:corpora-root ||
    "/" ||
    $corpusname ||
    "/" ||
    $playname
  let $url := $playpath || "/" || $filename
  let $uri := $config:api-base ||
    "/corpora/" ||
    $corpusname ||
    "/plays/" ||
    $playname
  return map {
    "uri": $uri,
    "url": $url,
    "filename": $filename,
    "playname": $playname,
    "corpusname": $corpusname,
    "collections":
      map {
        "corpus": $config:corpora-root || "/" || $corpusname,
        "play": $playpath
      },
    "files":
      map {
        "tei": $playpath || "/tei.xml",
        "metrics": $playpath || "/metrics.xml",
        "rdf": $playpath || "/rdf.xml",
        "git": $playpath || "/git.xml",
        "sitelinks": $playpath || "/sitelinks.xml",
        "sync": $playpath || "/sync.xml"
      }
  }
};

(:~
 : Return document for a play.
 :
 : @param $corpusname
 : @param $playname
 :)
declare function dutil:get-doc(
  $corpusname as xs:string,
  $playname as xs:string
) as node()* {
  let $paths := dutil:filepaths($corpusname, $playname)
  return doc($paths?files?tei)
};

(:~
 : Return DraCor ID of a play.
 :
 : @param $tei TEI document
 :)
declare function dutil:get-dracor-id($tei as element(tei:TEI)) as xs:string* {
  $tei/@xml:id/string()
};

(:~
 : Return the language of a node: the nearest non-empty `xml:lang` on the node
 : or its ancestors, otherwise the first language in `langUsage` of the TEI
 : document.
 :
 : @param $node Node in a TEI document
 :)
declare function dutil:get-language($node as node()) as xs:string? {
  let $lang-usage :=
  $node/ancestor-or-self::tei:TEI/tei:teiHeader/tei:profileDesc/tei:langUsage
  return (
    $node/ancestor-or-self::*[normalize-space(@xml:lang)][1]/@xml:lang,
    $lang-usage/tei:language[normalize-space(@ident)][1]/@ident
  )[1]/string()
};

(:~
 : Return the language of a play (see dracor-org/dracor-schema#209): the
 : language of `text/body` as determined by dutil:get-language().
 :
 : @param $tei TEI document
 :)
declare function dutil:get-play-language(
  $tei as element(tei:TEI)
) as xs:string? {
  dutil:get-language(($tei/tei:text/tei:body, $tei)[1])
};

(:~
 : Return the identifier URI of a play, e.g. https://dracor.org/id/ger000088.
 :
 : @param $id DraCor ID of the play
 :)
declare function dutil:play-uri($id as xs:string) as xs:string {
  $config:id-base || "/" || $id
};

(:~
 : Return the identifier URI of a corpus, e.g. https://dracor.org/id/ger.
 :
 : @param $corpusname Name of the corpus
 :)
declare function dutil:corpus-uri($corpusname as xs:string) as xs:string {
  $config:id-base || "/" || $corpusname
};

(:~
 : Return the play ID or corpus name identified by a DraCor identifier URI.
 :
 : Besides the configured identifier base, URIs based on the origin of the API
 : base (e.g. http://localhost:8088/id/ger000088) are accepted as well. Any
 : legal XML ID is accepted after the base.
 :
 : @param $uri Identifier URI
 : @return ID or corpus name, empty if the URI is not a DraCor identifier
 :)
declare function dutil:uri-to-id($uri as xs:string) as xs:string? {
  let $ids :=
    for $base in distinct-values(($config:id-base, $config:api-origin || "/id"))
    where starts-with($uri, $base || "/")
    return substring-after($uri, $base || "/")
  return $ids[. castable as xs:NCName][1]
};

(:~
 : Return the TEI document of a play by its DraCor ID.
 :
 : @param $id DraCor ID of the play
 :)
declare function dutil:get-play-by-id($id as xs:string) as element(tei:TEI)? {
  (collection($config:corpora-root)/tei:TEI[@xml:id = $id])[1]
};

(:~
 : Retrieve the speaker children of a given element and return the distinct IDs
 : referenced in @who attributes of those elements.
 :)
declare function dutil:distinct-speakers($parent as element()*) as item()* {
  let $whos :=
    for $w in $parent//tei:sp/@who
    return tokenize(normalize-space($w), "\s+")
  for $ref in distinct-values($whos)
  (: catch invalid references :)(: (see https://github.com/dracor-org/gerdracor/issues/6) :)
  where string-length($ref) > 1
  return substring($ref, 2)
};

(:~
 : Retrieve list of speaker IDs of a play filtered by gender, role or relation
 :
 : This function retrieve a list of IDs from the particDesc of a play that
 : can be filtered by gender, role and/or relation.
 :
 : The $relation parameter should be a value used in the `name` attribute of
 : the tei:listRelation/tei:relation element. For directed relations the active
 : or passive side can be selected using the $relation-role parameter.
 :
 : To support the behavior in API versions prior to 1.1.0 the relation role can
 : also be specified by suffixing the relation name with '_active' or
 : '_passive'. The $relation-role parameter, when used together with a suffix,
 : will have precedence.
 :
 : @param $tei Document element
 : @param $gender Gender of speaker
 : @param $role Role of speaker.
 : @param $relation Relation of speakers (mutual participants).
 : @param $relation-active Relation of speakers (active participants).
 : @param $relation-passive Relation of speakers (passive participants).
 :)
declare function dutil:get-filtered-speakers(
  $tei as element(tei:TEI),
  $gender as xs:string*,
  $role as xs:string*,
  $relation as xs:string*,
  $relation-active as xs:string*,
  $relation-passive as xs:string*
) as xs:string* {
  let $genders := tokenize($gender, ",")
  let $roles := tokenize($role, ",")

  (: extract possible relation role from $relation :)
  let $ana := analyze-string($relation, "_(active|passive)$")
  let $rel := $ana//fn:non-match/text()
  let $suffix := $ana//fn:group[@nr = "1"]/text()

  let $mutual := if (not($suffix)) then
    $rel
  else (
  )
  let $active := if ($relation-active) then
    $relation-active
  else if ($suffix eq "active") then
    $rel
  else (
  )
  let $passive := if ($relation-passive) then
    $relation-passive
  else if ($suffix eq "passive") then
    $rel
  else (
  )

  let $listPerson := $tei//tei:particDesc/tei:listPerson
  let $relations := $listPerson/tei:listRelation
  let $ids := $listPerson/(tei:person | tei:personGrp)[(
    not($gender) or @sex = $genders
  ) and
    (not($role) or tokenize(@role, "\s+") = $roles)]/@xml:id/string()

  let $filtered :=
    for $id in $ids
    return if (not($mutual) and not($active) and not($passive)) then
      $id
    else if (
      $relations/tei:relation[(
        @name = $mutual and contains(@mutual || " ", "#" || $id || " ")
      ) or
        (@name = $active and contains(@active || " ", "#" || $id || " ")) or
        (@name = $passive and contains(@passive || " ", "#" || $id || " "))]
    ) then
      $id
    else (
    )

  return $filtered
};

(:~
 : Extract plain text from document or element.
 :
 : @param $node element
 : @return Plain text content
 :)
declare function dutil:extract-text($node as node()) as xs:string {
  let $xsl := doc("/db/apps/dracor-v1/tei-to-txt.xsl")
  let $text := transform:transform($node, $xsl, ())
  (: trim leading spaces :)
  return replace($text, "\n +", "&#10;") => replace("^\s+", "")
};

(:~
 : Retrieve and filter spoken text
 :
 : This function selects the `tei:p` and `tei:l` elements inside the `tei:sp`
 : descendants of a given element $parent and strips them of possible stage
 : directions (`tei:stage`). Optionally the `sp` elements can be limited to
 : those referencing the ID $speaker in their @who attribute.
 :
 : @param $parent Element to search in
 : @param $speaker Speaker ID
 :)
declare function dutil:get-speech(
  $parent as element(),
  $speaker as xs:string?
) as item()* {
  let $lines := $parent//tei:sp[not($speaker) or
    tokenize(@who) = "#" || $speaker]//(tei:p | tei:l)
  return functx:remove-elements-deep($lines, ("*:stage", "*:note"))
};

(:~
 : Retrieve and filter spoken text by sex
 :
 : This function selects the `tei:p` and `tei:l` elements inside those `tei:sp`
 : descendants of a given element $parent that reference a speaker with the
 : given sex. It then strips these elements possible stage directions
 : (`tei:stage`).
 :
 : @param $parent Element to search in
 : @param $sex Sex of speaker
 :)
declare function dutil:get-speech-by-sex(
  $parent as element(),
  $sex as xs:string+
) as item()* {
  let $ids := $parent/ancestor::tei:TEI//tei:particDesc/tei:listPerson/(
    tei:person | tei:personGrp
  )[@sex = $sex]/@xml:id/string()
  let $refs :=
    for $id in $ids
    return "#" || $id
  let $sp := $parent//tei:sp[@who = $refs]//(tei:p | tei:l)
  return functx:remove-elements-deep($sp, ("*:stage", "*:note"))
};

(:~
 : Retrieve and filter spoken text by sex, role and/or relation
 :
 : This function selects the `tei:p` and `tei:l` elements inside those `tei:sp`
 : descendants of a given element $parent that reference a speaker with the
 : given sex, role and/or relation. It then strips these elements of possible
 : stage directions and notes (`tei:stage`, `tei:note`).
 :
 : For the relation parameter also see dutil:get-filtered-speakers().
 :
 : @param $parent Element to search in
 : @param $sex Sex of speaker
 : @param $role Role of speaker
 : @param $relation Relation of speakers
 : @param $relation-active Relation of speakers (active participants)
 : @param $relation-passive Relation of speakers (passive participants)
 :)
declare function dutil:get-speech-filtered(
  $parent as element(),
  $sex as xs:string*,
  $role as xs:string*,
  $relation as xs:string*,
  $relation-active as xs:string*,
  $relation-passive as xs:string*
) as item()* {
  let $speakers := dutil:get-filtered-speakers(
    $parent/ancestor::tei:TEI,
    $sex,
    $role,
    $relation,
    $relation-active,
    $relation-passive
  )

  let $refs :=
    for $id in $speakers
    return "#" || $id
  let $sp := $parent//tei:sp[@who = $refs]//(tei:p | tei:l)
  return functx:remove-elements-deep($sp, ("*:stage", "*:note"))
};

(:~
 : Count words in spoken text, optionally limited to the speaker identified by
 : ID $speaker referenced in @who attributes of `tei:sp` elements.
 :
 : If this function detects any `tei:w` descendants inside `tei:sp` elements,
 : it will use those to determine the number of spoken words. Otherwise the word
 : count will be based on tokenization by subsequent non-word characters
 : (`\W+`).
 :
 : @param $parent Element to search in
 : @param $speaker Speaker ID
 :)
declare function dutil:num-of-spoken-words(
  $parent as element(),
  $speaker as xs:string?
) as item()* {
  if ($parent//tei:sp//tei:w) then
    let $words := $parent//tei:sp[not($speaker) or
      tokenize(@who) = "#" || $speaker]//(tei:l | tei:p)//tei:w[not(
      ancestor::tei:stage
    )]
    return count($words)
  else
    let $sp := dutil:get-speech($parent, $speaker)
    let $txt := string-join($sp/normalize-space(), " ")
    return count(tokenize($txt, "\W+")[not(. = "")])
};

(:~
 : Return the `citeStructure` element that declares scene-level segmentation
 : within the given element tree, if any. Only `citeStructure` elements with
 : `@unit = "scene"` are considered — other citation units (act, page, line,
 : ...) are not appropriate as segments for co-occurrence networks.
 :
 : @param $context Any element that may contain teiHeader/encodingDesc
 :)
declare function dutil:get-scene-cite-structure(
  $context as element()*
) as element()? {
  $context//tei:encodingDesc/tei:refsDecl/tei:citeStructure[@match][@unit =
    "scene"][1]
};

(:~
 : Return the corpus-level `citeStructure` for the play $tei by looking it up
 : in the sibling `corpus.xml`. Returns empty-sequence if $tei is not backed
 : by a stored document or the corpus.xml has no citeStructure.
 :)
declare function dutil:get-corpus-scene-cite-structure(
  $tei as element()*
) as element()? {
  let $base := base-uri($tei[1])
  return if (not($base)) then (
  ) else
    let $corpus-url := dutil:filepaths($base)?collections?corpus ||
      "/corpus.xml"
    return if (not(doc-available($corpus-url))) then (
    ) else
      dutil:get-scene-cite-structure(doc($corpus-url)/*)
};

(:~
 : Return true when a citeStructure/@match XPath expression only uses
 : constructs from a narrow allow-list of pure, side-effect-free XPath.
 :
 : The expression is fed to `util:eval-inline`, which evaluates XQuery as the
 : user running the request or job (admin in the sync jobs), so this must not
 : be a blacklist. The expression is split into tokens of an allow-listed
 : subset of XPath: string literals, numbers, names, `::`, `//`, `..`, `!=`
 : and the characters `/ [ ] ( ) @ . , = | + - *`. Anything else rejects it,
 : among others `#` (named function references), `$`, `{`, `}`, `;`, `?`,
 : `!` and `<`/`>` (direct constructors, whose content isn't XPath). So does
 : a `(` directly followed by a colon, even inside a string literal: it opens
 : an XQuery comment, and a comment made of the tokens `(`, `::` and `)` could
 : hide a quote that opens a string literal for this check only. A name
 : followed by `(` must be one of the allowed functions or an operator
 : keyword, so no other function can be called: the only other ways to call
 : one need a function item, which none of the tokens can make.
 :)
declare function dutil:is-safe-cite-match($xpath as xs:string) as xs:boolean {
  let $allowed-functions := (
    "position",
    "last",
    "not",
    "name",
    "local-name",
    "text",
    "node",
    "true",
    "false",
    "starts-with",
    "ends-with",
    "contains",
    "matches",
    "string",
    "string-length",
    "normalize-space",
    "count",
    "boolean",
    "number"
  )
  (: keywords that can precede "(" without being a function call :)
  let $operators := (
    "and",
    "or",
    "eq",
    "ne",
    "lt",
    "le",
    "gt",
    "ge",
    "is",
    "to",
    "div",
    "idiv",
    "mod",
    "union",
    "intersect",
    "except"
  )
  (:
   : The alternatives are tried in this order at each position. Names are
   : ASCII since \w would also match symbols like $, < and =.
   :)
  let $name := "[A-Za-z_][A-Za-z0-9_.\-]*"
  let $token := string-join(
    (
      "'([^']|'')*'",
      '"([^"]|"")*"',
      "[0-9]+(\.[0-9]+)?",
      "(\*|" || $name || ")(:(" || $name || "|\*))?",
      "::",
      "//",
      "\.\.",
      "!=",
      "[/\[\]()@.,=|+*\-]",
      "\s+"
    ),
    "|"
  )
  let $analysis := analyze-string($xpath, $token)
  let $tokens := $analysis/fn:match/string()[normalize-space()]
  return string-length($xpath) le 1000 and
    not(contains($xpath, "(:")) and
    not($analysis/fn:non-match) and
    (
      every
        $i in
        1 to count($tokens) - 1 satisfies
        $tokens[$i + 1] ne "(" or
          not(matches($tokens[$i], "^[A-Za-z_]")) or
          $tokens[$i] = ($allowed-functions, $operators)
    )
};

(:~
 : Retrieve `div` elements considered a segment. These are usually `div`s
 : containing `sp` elements. However, also included are 'empty' scenes with no
 : speakers, e.g. those consisting only of stage directions.
 :
 : Precedence for choosing segments:
 : 1. `refsDecl/citeStructure` declared in the play's TEI header
 : 2. `refsDecl/citeStructure` declared in the corpus's `corpus.xml`
 : 3. Hand-written heuristic based on `div`/`div1`/`div2` conventions
 :
 : @param $tei The TEI root element of a play
 :)
declare function dutil:get-segments($tei as element()*) as element()* {
  let $cite-structure := (
    dutil:get-scene-cite-structure($tei),
    dutil:get-corpus-scene-cite-structure($tei)
  )[1]
  let $match := $cite-structure/@match/string()
  return if ($cite-structure and dutil:is-safe-cite-match($match)) then
    (:
     : replace the "/tei:TEI" anchor with "." so the remainder is
     : evaluated from $tei as context. Preserves any following "/"
     : or "//" so descendant steps stay descendant steps.
     :)
    let $relative := replace($match, "^\s*/tei:TEI", ".")
    return util:eval-inline($tei, $relative)
  else
    let $_ := if ($cite-structure) then
      util:log-system-out(
        "dutil:get-segments: refusing unsafe citeStructure/@match: " || $match
      )
    else (
    )
    return dutil:get-segments-heuristic($tei)
};

declare function dutil:get-segments-heuristic(
  $tei as element()*
) as element()* {
  if (not($tei//tei:body//(tei:div | tei:div1))) then
    (: missing segmentation :)
    $tei//tei:body
  else if ($tei//tei:body//tei:div2[@type = "scene"]) then
    (: romdracor :)
    (:
     : plautus-trinummus has the prologue coded as div1 which is why we
     : recognize div1 without div2 children as segment
     :)
    $tei//tei:body//(
      tei:div2[@type = "scene"] | tei:div1[tei:sp and not(tei:div2)]
    )
  else if ($tei//tei:body//tei:div1) then
    (: greekdracor :)
    $tei//tei:body//tei:div1
  else
    (: for all others we rely on divs having sp children :)
    $tei//tei:body//tei:div[tei:sp or (@type = "scene" and not(.//tei:sp))]
};

declare function local:get-year($iso-date as xs:string) as xs:string* {
  let $parts := tokenize($iso-date, "-")
  (:
    When the first part after tokenizing is empty we have a negative, i.e. BCE,
    year and prepend it with "-". Otherwise we consider the first part a CE
    year.
  :)
  return if ($parts[1] eq "") then
    "-" || $parts[2]
  else
    $parts[1]
};

(:~
 : Retrieve `written`, `premiere` and `print` years as ISO 8601 strings for the
 : play passed in $tei.
 :
 : @param $tei The TEI root element of a play
 : @return Map of years
 :)
declare function dutil:get-years-iso($tei as element(tei:TEI)*) as map(*) {
  (: DEPRECATED: remove standOff support in v2 :)
  let $dates := $tei/(
    tei:standOff | tei:teiHeader//tei:sourceDesc
  )/tei:listEvent/tei:event[@type = ("print", "premiere", "written")][@when or
    @notAfter or
    @notBefore]

  let $years := map:merge(
    for $d in $dates
    let $type := $d/@type/string()
    let $year := if ($d/@when) then
      local:get-year($d/@when/string())
    else if ($d/@notBefore and $d/@notAfter) then
      local:get-year($d/@notBefore/string()) ||
        "/" ||
        local:get-year($d/@notAfter/string())
    else if ($d/@notAfter) then
      "<" || local:get-year($d/@notAfter/string())
    else
      ">" || local:get-year($d/@notBefore/string())
    return map:entry($type, $year)
  )

  return $years
};

(:~
 : Retrieve `written`, `premiere` and `print` years for the play passed in $tei.
 :
 : @param $tei The TEI root element of a play
 : @return Map of years
 :)
declare function dutil:get-years($tei as element(tei:TEI)*) as map(*) {
  (: DEPRECATED: remove standOff support in v2 :)
  let $dates := $tei/(
    tei:standOff | tei:teiHeader//tei:sourceDesc
  )/tei:listEvent/tei:event[@type = ("print", "premiere", "written")][@when or
    @notAfter or
    @notBefore]

  let $years := map:merge(
    for $d in $dates
    let $type := $d/@type/string()

    let $date := if ($d/@when) then
      $d/@when/string()
    else if ($d/@notAfter) then
      $d/@notAfter/string()
    else
      $d/@notBefore/string()

    let $year := if (matches($date, "^[0-9]{4}")) then
      substring($date, 1, 4)
    else if (matches($date, "^-[0-9]{4}")) then
      substring($date, 1, 5)
    else (
    )

    return if ($year) then
      map:entry($type, $year)
    else (
    )
  )

  return $years
};

(:~
 : Retrieve premiere date for the play passed in $tei.
 :
 : This function only returns a value when the exact date of the premiere in ISO
 : format (YYYY-MM-DD) is specified in sourceDesc/listEvent.
 :
 : @param $tei The TEI root element of a play
 : @return ISO date string
 :)
declare function dutil:get-premiere-date(
  $tei as element(tei:TEI)*
) as xs:string* {
  (: DEPRECATED: remove standOff support in v2 :)
  let $date := $tei/(
    tei:standOff | tei:teiHeader//tei:sourceDesc
  )/tei:listEvent/tei:event[@type = "premiere"]/@when
  return if (matches($date[1], "^-?[0-9]{4}-[0-9]{2}-[0-9]{2}")) then
    $date[1]
  else (
  )
};

(:~
 : Determine the most fitting year from `written`, `premiere` and `print` of
 : the play passed in $tei.
 :
 : @param $tei The TEI root element of a play
 :)
declare function dutil:get-normalized-year(
  $tei as element(tei:TEI)*
) as xs:integer* {
  let $years := dutil:get-years($tei)

  let $written := $years?written
  let $premiere := $years?premiere
  let $print := $years?print

  let $published := if ($print and $premiere) then (
    if (xs:integer($premiere) < xs:integer($print)) then
      $premiere
    else
      $print
  ) else if ($premiere) then
    $premiere
  else
    $print

  let $year := if ($written and $published) then
    if (xs:integer($published) - xs:integer($written) > 10) then
      $written
    else
      $published
  else if ($written) then
    $written
  else
    $published

  return xs:integer($year)
};

(:~
 : Count number of site links for play identified by $wikidata-id.
 :
 : @param $wikidata-id
 :)
declare function dutil:count-sitelinks(
  $wikidata-id as xs:string*,
  $corpusname as xs:string
) {
  let $col := concat($config:corpora-root, "/", $corpusname)
  return if ($wikidata-id) then
    count(collection($col)/sitelinks[@id = $wikidata-id]/uri)
  else (
  )
};

(:~
 : Get the root elements of all corpus.xml documents.
 :
 : The root element of a corpus.xml is a teiHeader. Since plays have a TEI root
 : element, a teiHeader root unambiguously identifies a corpus document.
 :
 : The corpus.xml documents are looked up by path, which is much faster than
 : a step on the whole corpora collection.
 :
 : @return teiHeader elements (or deprecated dracorCorpus or teiCorpus
 : elements wrapping the teiHeader)
 :)
declare function dutil:corpora() as element()* {
  if (xmldb:collection-available($config:corpora-root)) then
    for $collection in xmldb:get-child-collections($config:corpora-root)
    let $url := $config:corpora-root || "/" || $collection || "/corpus.xml"
    return if (doc-available($url)) then
      dutil:corpus-root(doc($url)/*)
    else (
    )
  else (
  )
};

(:~
 : Filter elements that can be the root element of a corpus.xml.
 :
 : @param $elements Elements to filter
 : @return teiHeader elements (or deprecated dracorCorpus or teiCorpus
 : elements)
 :)
declare function dutil:corpus-root($elements as element()*) as element()* {
  (: DEPRECATED: remove dracorCorpus and teiCorpus support in v2 :)
  $elements[self::tei:teiHeader or
    self::tei:dracorCorpus or
    self::tei:teiCorpus]
};

(:~
 : Get the teiHeader of corpus documents.
 :
 : @param $corpus Root elements of corpus.xml documents
 : @return teiHeader elements
 :)
declare function dutil:corpus-header(
  $corpus as element()*
) as element(tei:teiHeader)* {
  $corpus/(self::tei:teiHeader | tei:teiHeader)
};

(:~
 : Get root element of the corpus.xml for corpus identified by $corpusname.
 :
 : @param $corpusname
 : @return teiHeader element (or deprecated dracorCorpus or teiCorpus element)
 :)
declare function dutil:get-corpus($corpusname as xs:string) as element()* {
  dutil:corpora()[dutil:corpus-header(.)//tei:publicationStmt/tei:idno[(
    not(@type) or (@type = "URI" and @xml:base = "https://dracor.org/")
  ) and
    . = $corpusname]]
};

declare function local:to-markdown($input as element()) as item()* {
  for $child in $input/node()
  return if ($child instance of element()) then (
    if (name($child) = "ref") then
      "[" || $child/text() || "](" || $child/@target || ")"
    else if (name($child) = "hi") then
      "**" || $child/text() || "**"
    else
      local:to-markdown($child)
  ) else
    $child
};

declare function local:markdown($input as element()) as item()* {
  normalize-space(string-join(local:to-markdown($input), ""))
};

(:~
 : Return the languages declared in `langUsage` of a corpus.xml, as encoded
 : (with whitespace normalized) and in document order, without duplicates.
 :
 : @param $corpus Root element of the corpus.xml
 :)
declare function dutil:get-corpus-languages(
  $corpus as element()?
) as xs:string* {
  let $idents := dutil:corpus-header(
    $corpus
  )/tei:profileDesc/tei:langUsage/tei:language/@ident!normalize-space()[.]
  for $ident at $i in $idents
  where not($ident = subsequence($idents, 1, $i - 1))
  return $ident
};

(:~
 : Get basic information for corpus identified by $corpusname.
 :
 : @param $corpusname
 : @return map
 :)
declare function dutil:get-corpus-info($corpus as element()*) as map(*)* {
  (: IMPORTANT: do not assign any text() nodes to variables emitted with the
    returned map. These will vanish when the corpus.xml is deleted and thus
    break load:load-corpus(). (the "recreating null" problem)
  :)
  let $header := dutil:corpus-header($corpus[1])
  let $name := $header//tei:publicationStmt/tei:idno[not(@type) or
    (@type = "URI" and @xml:base = "https://dracor.org/")][1]/string()
  let $title := $header/tei:fileDesc/tei:titleStmt/tei:title[1]/string()
  let $acronym := $header/tei:fileDesc/tei:titleStmt/tei:title[@type =
    "acronym"][1]/string()
  (: a corpus.xml might have both an idno and a ref of type repo :)
  let $repo := (
    $header//tei:publicationStmt/(
      tei:idno[@type = "repo"] | tei:ref[@type = "repo"]/@target
    )
  )[1]/string()
  let $projectDesc := $header/tei:encodingDesc/tei:projectDesc
  let $licence := $header//tei:publicationStmt/tei:availability/tei:licence
  let $description := if ($projectDesc) then (
    let $paras :=
      for $p in $projectDesc/tei:p
      return local:markdown($p)
    return string-join($paras, "&#10;&#10;")
  ) else (
  )
  let $languages := dutil:get-corpus-languages($corpus[1])
  let $git-file := $config:corpora-root || "/" || $name || "/git.xml"
  let $sha := doc($git-file)/git/sha/string()

  return if ($header) then (
    map:merge(
      (
        map:entry("name", $name),
        map:entry("title", $title),
        map:entry(
          "acronym",
          if ($acronym) then
            $acronym
          else (
            functx:capitalize-first($name) || "DraCor"
          )
        ),
        if ($sha) then
          map:entry("commit", $sha)
        else (
        ),
        if ($repo) then
          map:entry("repository", $repo)
        else (
        ),
        if ($description) then
          map:entry("description", $description)
        else (
        ),
        if (exists($languages)) then
          map:entry("languages", array { $languages })
        else (
        ),
        if ($licence) then
          map:entry("licence", normalize-space($licence[1]))
        else (
        ),
        (: like licence, the URL of the first licence only :)
        if ($licence[1]/@target) then
          map:entry("licenceUrl", $licence[1]/@target/string())
        else (
        )
      )
    )
  ) else (
  )
};

(:~
 : Get basic information for corpus identified by $corpusname.
 :
 : @param $corpusname
 : @return map
 :)
declare function dutil:get-corpus-info-by-name(
  $corpusname as xs:string
) as map(*)* {
  let $corpus := dutil:get-corpus($corpusname)
  return dutil:get-corpus-info($corpus)
};

(:~
 : Get root element of the corpus.xml for the corpus in repository $repo.
 :
 : @param $repo Repository URL
 : @return teiHeader element (or deprecated dracorCorpus or teiCorpus element)
 :)
declare function dutil:get-corpus-by-repo($repo as xs:string) as element()* {
  dutil:corpora()[dutil:corpus-header(.)//tei:publicationStmt/(
    tei:ref[@type = "repo" and @target = $repo] |
      tei:idno[@type = "repo" and . = $repo]
  )]
};

(:~
 : Expanded QName of an element in the form Q{namespace}local-name.
 :)
declare function dutil:qname-string($element as element()) as xs:string {
  "Q{" || namespace-uri($element) || "}" || local-name($element)
};

(:~
 : Check if $data can replace the corpus.xml of corpus $corpusname.
 :
 : The new document must have a corpus root element and keep the corpus name,
 : which also is the name of the corpus collection. If the corpus has a
 : repository, the document must keep it, too, since webhooks find the corpus
 : by its repository. Only a repository pinned to a branch (`repo#branch`) may
 : be replaced by the plain one, so a corpus can go back to following the main
 : branch.
 :
 : @param $data corpus.xml as document node or string
 : @param $corpusname Name of the corpus to be updated
 : @return Error message, empty sequence if $data is a valid replacement
 :)
declare function dutil:check-corpus-update(
  $data as item(),
  $corpusname as xs:string
) as xs:string? {
  let $element := if ($data instance of document-node()) then
    $data/*
  else if ($data instance of element()) then
    $data
  else
    try {
      parse-xml(
        if ($data instance of xs:base64Binary) then
          util:binary-to-string($data)
        else
          string($data)
      )/*
    } catch * { () }
  let $root := dutil:corpus-root($element)
  let $info := dutil:get-corpus-info($root)
  let $repo := dutil:get-corpus-info-by-name($corpusname)?repository
  let $allowed := ($repo, $repo!replace(., "#.*$", ""))

  return if (not($element)) then
    "corpus.xml is not well-formed XML"
  else if (not($root)) then
    "corpus.xml has unexpected root element " || dutil:qname-string($element)
  else if (not($info?name = $corpusname)) then
    "corpus.xml has name '" ||
      $info?name ||
      "' instead of '" ||
      $corpusname ||
      "'"
  else if (exists($repo) and not($info?repository = $allowed)) then
    "corpus.xml has repository '" ||
      string-join($info?repository, "', '") ||
      "' instead of '" ||
      string-join($repo, "', '") ||
      "'"
  else (
  )
};

(:~
 : Compile metrics for corpus identified by $corpusname.
 :
 : @param $corpusname
 : @return map
 :)
declare function dutil:get-corpus-metrics($corpusname as xs:string) as map(*) {
  let $collection-uri := concat($config:corpora-root, "/", $corpusname)
  let $col := collection($collection-uri)
  let $num-plays := count($col/tei:TEI)
  let $list := $col//tei:particDesc/tei:listPerson
  let $num-characters := count($list/(tei:person | tei:personGrp))
  let $num-male := count($list/(tei:person | tei:personGrp)[@sex = "MALE"])
  let $num-female := count($list/(tei:person | tei:personGrp)[@sex = "FEMALE"])
  let $num-text := count($col//tei:text)
  let $num-stage := count($col//tei:stage)
  let $num-sp := count($col//tei:sp)
  return map {
    "plays": $num-plays,
    "characters": $num-characters,
    "male": $num-male,
    "female": $num-female,
    "text": $num-text,
    "sp": $num-sp,
    "stage": $num-stage,
    "wordcount":
      map {
        "text": sum($col/metrics/text),
        "sp": sum($col/metrics/sp),
        "stage": sum($col/metrics/stage)
      },
    "updated": max($col/metrics/xs:dateTime(@updated))
  }
};

(:~
 : Extract text class information from TEI document.
 :
 : See https://github.com/dracor-org/dracor-api/issues/120
 :
 : @param $tei
 : @return sequence of strings (see $config:wd-text-classes for possible values)
 :)
declare function dutil:get-text-classes($tei as node()) as xs:string* {
  for $id in
    $tei//tei:textClass/tei:classCode[@scheme =
      "http://www.wikidata.org/entity/"]/string()
  where map:contains($config:wd-text-classes, $id)
  return $config:wd-text-classes($id)
};

(:~
 : Determine genre from text classes.
 :
 : @param $text-classes
 : @return string
 :)
declare function dutil:get-genre($text-classes as xs:string*) as xs:string? {
  (: return the first non-libretto text class if any, regardless of order :)
  $text-classes[. ne "Libretto"][1]
};

(:~
 : Calculate meta data for corpus.
 :
 : @param $corpusname
 : @return sequence of maps
 :)
declare function dutil:get-corpus-meta-data(
  $corpusname as xs:string
) as map(*)* {
  let $collection := concat($config:corpora-root, "/", $corpusname)

  for $tei in collection($collection)//tei:TEI
  let $id := dutil:get-dracor-id($tei)
  let $paths := dutil:filepaths(base-uri($tei))
  let $name := $paths?playname
  let $years := dutil:get-years-iso($tei)
  let $authors := dutil:get-authors($tei)
  let $titles := dutil:get-titles($tei)

  let $text-classes := dutil:get-text-classes($tei)

  let $num-speakers := count(dutil:distinct-speakers($tei))

  let $characters := $tei//tei:particDesc/tei:listPerson/(
    tei:person | tei:personGrp
  )
  let $num-male := count($characters[@sex = "MALE"])
  let $num-female := count($characters[@sex = "FEMALE"])
  let $num-unknown := count($characters[@sex = "UNKNOWN"])
  let $num-groups := count($characters[name() = "personGrp"])

  let $num-p := count($tei//tei:body//tei:sp//tei:p)
  (: for antilabe (i.e. lines with a 'part' attribute) we count only the initial
  ones :)
  let $num-l := count($tei//tei:body//tei:sp//tei:l[not(@part) or @part = "I"])

  let $metrics := doc($paths?files?metrics)/metrics
  let $max-degree-ids := tokenize($metrics/network/maxDegreeIds)
  let $wikidata-id := dutil:get-play-wikidata-id($tei)
  let $sitelink-count := dutil:count-sitelinks($wikidata-id, $corpusname)

  let $networkmetrics := map:merge(
    for $s in $metrics/network/*[not(name() = ("maxDegreeIds", "nodes"))]
    let $v := $s/text()
    return map:entry(
      $s/name(),
      if (xs:string(number($v)) != "NaN") then
        number($v)
      else
        $v
    )
  )

  let $digitalSource := dutil:get-source($tei)?url

  let $origSource := $tei//tei:sourceDesc//tei:bibl[@type = "originalSource"][1]
  let $origSourcePublisher := string-join(
    $origSource/tei:publisher!normalize-space(),
    ", "
  )
  let $origSourcePubPlace := string-join(
    $origSource/tei:pubPlace!normalize-space(),
    ", "
  )
  let $year := $origSource/tei:date
  let $origSourceYear := if (number($year)) then
    xs:integer($year)
  else (
  )
  (: NB: we currently do not support multiple biblScope elements as in
    https://dracor.org/id/ger000758 :)
  let $scope := $origSource/tei:biblScope[@unit = "page" and @from and @to][1]
  let $origSourceNumPages := if (
    $scope and number($scope/@to) and number($scope/@from)
  ) then
    number($scope/@to) - number($scope/@from) + 1
  else (
  )

  let $meta := map {
    "id": $id,
    "name": $name,
    "wikidataId": $wikidata-id,
    "normalizedGenre": dutil:get-genre($text-classes),
    "libretto": $text-classes = "Libretto",
    "firstAuthor": $authors[1]?shortname,
    "title": $titles?main,
    "subtitle":
      if ($titles?sub) then
        $titles?sub
      else (
      ),
    "language": dutil:get-play-language($tei),
    "numOfCoAuthors":
      if (count($authors) > 0) then
        count($authors) - 1
      else
        0,
    "maxDegreeIds":
      if (count($max-degree-ids) < 4) then
        string-join($max-degree-ids, "|")
      else
        "several characters",
    "numOfSegments": count(dutil:get-segments($tei)),
    "numOfActs": count($tei//tei:body//tei:div[@type = "act"]),
    "numOfScenes": count($tei//tei:body//tei:div[@type = "scene"]),
    "numOfSpeakers": $num-speakers,
    "numOfSpeakersMale": $num-male,
    "numOfSpeakersFemale": $num-female,
    "numOfSpeakersUnknown": $num-unknown,
    "numOfPersonGroups": $num-groups,
    "numOfP": $num-p,
    "numOfL": $num-l,
    "wikipediaLinkCount": $sitelink-count,
    "wordCountText": xs:integer($metrics/text/string()),
    "wordCountSp": xs:integer($metrics/sp/string()),
    "wordCountStage": xs:integer($metrics/stage/string()),
    "datePremiered": dutil:get-premiere-date($tei),
    "yearWritten": $years?written,
    "yearPremiered": $years?premiere,
    "yearPrinted": $years?print,
    "yearNormalized": xs:integer(dutil:get-normalized-year($tei)),
    "digitalSource": $digitalSource,
    "originalSourcePublisher":
      if ($origSourcePublisher) then
        $origSourcePublisher
      else (
      ),
    "originalSourcePubPlace":
      if ($origSourcePubPlace) then
        $origSourcePubPlace
      else (
      ),
    "originalSourceYear": $origSourceYear,
    "originalSourceNumberOfPages": $origSourceNumPages
  }
  order by $name
  return map:merge(($meta, $networkmetrics))
};

(:~
 : Extract full name from author element.
 :
 : @param $person author or editor element
 : @return string
 :)
declare function dutil:get-full-name($person as element()) {
  if ($person/tei:persName) then
    normalize-space($person/tei:persName[1])
  else if ($person/tei:name) then
    normalize-space($person/tei:name[1])
  else
    normalize-space($person)
};

(:~
 : Extract full name from author element by language.
 :
 : @param $person author or editor element
 : @param $lang language code
 : @return string
 :)
declare function dutil:get-full-name($person as element(), $lang as xs:string) {
  if ($person/tei:persName[@xml:lang = $lang]) then
    normalize-space($person/tei:persName[@xml:lang = $lang][1])
  else if ($person/tei:name[@xml:lang = $lang]) then
    normalize-space($person/tei:name[@xml:lang = $lang][1])
  else (
  )
};

declare function local:build-short-name($name as element()) {
  if ($name/tei:surname) then
    let $n := if ($name/tei:surname[@sort = "1"]) then
      $name/tei:surname[@sort = "1"]
    else
      $name/tei:surname[1]
    return normalize-space($n)
  else
    normalize-space($name)
};

(:~
 : Extract short name from author element.
 :
 : @param $person author or editor element
 : @return string
 :)
declare function dutil:get-short-name($person as element()) {
  let $name := if ($person/tei:persName) then
    $person/tei:persName[1]
  else if ($person/tei:name) then
    $person/tei:name[1]
  else (
  )

  return if (not($name)) then
    normalize-space($person)
  else
    local:build-short-name($name)
};

(:~
 : Extract short name from author element by language.
 :
 : @param $person author or editor element
 : @param $lang language code
 : @return string
 :)
declare function dutil:get-short-name(
  $person as element(),
  $lang as xs:string
) {
  let $name := if ($person/tei:persName[@xml:lang = $lang]) then
    $person/tei:persName[@xml:lang = $lang][1]
  else if ($person/tei:name[@xml:lang = $lang]) then
    $person/tei:name[@xml:lang = $lang][1]
  else (
  )

  return if (not($name)) then (
  ) else
    local:build-short-name($name)
};

declare function local:build-sort-name($name as element()) {
  (:
   : If there is a surname and it is not the first element in the name we
   : rearrange the name to put it first. Otherwise we just return the normalized
   : text as written in the document.
   :)
  if ($name/tei:surname and not($name/tei:*[1] = $name/tei:surname)) then
    let $start := if ($name/tei:surname[@sort = "1"]) then
      $name/tei:surname[@sort = "1"]
    else
      $name/tei:surname[1]

    return string-join(
      ($start, $start/(following-sibling::text() | following-sibling::*)),
      ""
    )
      => normalize-space() ||
      ", " ||
      string-join($start/(preceding-sibling::text() | preceding-sibling::*), "")
        => normalize-space()
  else
    normalize-space($name)
};

(:~
 : Extract name from author element that is suitable for sorting.
 :
 : @param $person author or editor element
 : @return string
 :)
declare function dutil:get-sort-name($person as element()) {
  let $name := if ($person/tei:persName) then
    $person/tei:persName[1]
  else if ($person/tei:name) then
    $person/tei:name[1]
  else (
  )

  return if (not($name)) then
    normalize-space($person)
  else
    local:build-sort-name($name)
};

(:~
 : Extract name by language from author element that is suitable for sorting.
 :
 : @param $person author or editor element
 : @param $lang language code
 : @return string
 :)
declare function dutil:get-sort-name($person as element(), $lang as xs:string) {
  let $name := if ($person/tei:persName[@xml:lang = $lang]) then
    $person/tei:persName[@xml:lang = $lang][1]
  else if ($person/tei:name[@xml:lang = $lang]) then
    $person/tei:name[@xml:lang = $lang][1]
  else (
  )

  return if (not($name)) then (
  ) else
    local:build-sort-name($name)
};

declare function local:get-person-record($person as element()) as map(*) {
  let $name := dutil:get-sort-name($person)
  let $fullname := dutil:get-full-name($person)
  let $shortname := dutil:get-short-name($person)
  let $nameEn := dutil:get-sort-name($person, "en")
  let $fullnameEn := dutil:get-full-name($person, "en")
  let $shortnameEn := dutil:get-short-name($person, "en")
  let $refs := array
    {
      for $idno in $person/tei:idno[@type]
      let $ref := $idno => normalize-space()
      let $type := string($idno/@type)
      return map {"ref": $ref, "type": $type}
    }
  let $aka := array
    {
      for $name in $person/tei:persName[position() > 1]
      return $name => normalize-space()
    }

  return map:merge(
    (
      map {
        "name": $name,
        "fullname": $fullname,
        "shortname": $shortname,
        "refs": $refs
      },
      if ($person/@role) then
        map {"role": $person/@role/string()}
      else (
      ),
      if ($nameEn) then
        map {"nameEn": $nameEn}
      else (
      ),
      if ($fullnameEn) then
        map {"fullnameEn": $fullnameEn}
      else (
      ),
      if ($shortnameEn) then
        map {"shortnameEn": $shortnameEn}
      else (
      ),
      if (array:size($aka) > 0) then
        map {"alsoKnownAs": $aka}
      else (
      )
    )
  )
};

(:~
 : Retrieve author data from TEI.
 :
 : @param $tei
 :)
declare function dutil:get-authors($tei as node()) as map(*)* {
  for $author in
    $tei//tei:fileDesc/tei:titleStmt/tei:author[not(@role = "illustrator")]
  return local:get-person-record($author)
};

declare function dutil:get-editors($tei as element(tei:TEI)) as map(*)* {
  for $editor in $tei//tei:fileDesc/tei:titleStmt/tei:editor
  return local:get-person-record($editor)
};

(:~
 : Retrieve title and subtitle from TEI.
 :
 : @param $tei
 :)
declare function dutil:get-titles($tei as element(tei:TEI)) as map(*) {
  let $title := $tei//tei:fileDesc/tei:titleStmt/tei:title[not(
    @type = "sub"
  )][1]/normalize-space()
  let $subtitle := $tei//tei:titleStmt/tei:title[@type =
    "sub"][1]/normalize-space()
  return map:merge(
    (
      if ($title) then
        map {"main": $title}
      else (
      ),
      if ($subtitle) then
        map {"sub": $subtitle}
      else (
      )
    )
  )
};

(:~
 : Retrieve title and subtitle from TEI by language.
 :
 : @param $tei
 : @param $lang
 :)
declare function dutil:get-titles(
  $tei as element(tei:TEI),
  $lang as xs:string
) as map(*) {
  if ($lang = dutil:get-play-language($tei)) then
    dutil:get-titles($tei)
  else
    let $title := $tei//tei:fileDesc/tei:titleStmt/tei:title[@xml:lang =
      $lang and
      (not(@type) or @type = "main")][1]/normalize-space()
    let $subtitle := $tei//tei:titleStmt/tei:title[@type = "sub" and
      @xml:lang = $lang][1]/normalize-space()
    return map:merge(
      (
        if ($title) then
          map {"main": $title}
        else (
        ),
        if ($subtitle) then
          map {"sub": $subtitle}
        else (
        )
      )
    )
};

(:~
 : Retrieve digital source from TEI document.
 :
 : @param $tei
 :)
declare function dutil:get-source($tei as element(tei:TEI)) as map(*)? {
  let $source := $tei//tei:sourceDesc/tei:bibl[@type = "digitalSource"][1]
  return if (count($source)) then
    map:merge(
      (
        if ($source/tei:ref[@target]) then
          map {"name": $source/tei:ref[@target][1]/normalize-space()}
        (: deprecated :)
        else if ($source/tei:name) then
          map {"name": $source/tei:name[1]/normalize-space()}
        else (
        ),
        if ($source/tei:ref[@target]) then
          map {"url": $source/tei:ref[@target][1]/@target/string()}
        (: deprecated :)
        else if ($source/tei:idno[@type = "URL"]) then
          map {"url": $source/tei:idno[@type = "URL"][1]/normalize-space()}
        else (
        )
      )
    )
  else (
  )
};

(:~
 : Extract Wikidata QID for play.
 :
 : @param $tei TEI element
 : @see https://dracor.org/doc/odd#section-play-wikidata
 :)
declare function dutil:get-play-wikidata-id($tei as element(tei:TEI)) {
  let $idno := $tei/tei:teiHeader/tei:fileDesc/tei:sourceDesc/tei:bibl[@type eq
    "wikidata"]/tei:idno[matches(normalize-space(.), "^Q[1-9]\d*$")]
  (: DEPRECATED: remove standOff support in v2 :)
  let $uri := $tei/tei:standOff/tei:listRelation/tei:relation[@name =
    "wikidata"][1]/@passive/string()

  return if (count($idno)) then
    normalize-space($idno[1])
  else if (
    starts-with($uri, "http://www.wikidata.org/entity/") and
      matches($uri, "/Q[1-9]\d*$")
  ) then
    tokenize($uri, "/")[last()]
  else (
  )
};

(:~
 : Extract all Wikidata IDs for plays in a corpus.
 :
 : @param $corpus Corpus name
 :)
declare function dutil:get-play-wikidata-ids($corpus as xs:string) {
  let $collection := $config:corpora-root || "/" || $corpus
  return (
    for $idno in
      collection(
        $collection
      )/tei:TEI/tei:teiHeader/tei:fileDesc/tei:sourceDesc/tei:bibl[@type =
        "wikidata"]/tei:idno[matches(normalize-space(.), "^Q[1-9]\d*$")]
    return normalize-space($idno),
    (: DEPRECATED: remove standOff support in v2 :)
    for $uri in
      collection(
        $collection
      )/tei:TEI/tei:standOff/tei:listRelation/tei:relation[@name =
        "wikidata"]/@passive/string()
    return if (
      starts-with($uri, "http://www.wikidata.org/entity/") and
        matches($uri, "/Q[1-9]\d*$")
    ) then
      tokenize($uri, "/")[last()]
    else (
    )
  )
};

(:~
 : Retrieve Wikidata ID from element with `ana` attribute.
 :
 : @param $e element with 'ana' attribute
 :
 : NB: we make the $e parameter optional to gracefully handle cases where no
 : `person` element is found in `particDesc` for a given speaker ID. We may
 : consider to change this after stricter schematron rules are in place. See
 : https://github.com/dracor-org/dracor-schema/issues/16#issuecomment-887005105.
 :)
(: DEPRECATED: @ana on person/personGrp for Wikidata IDs — remove in v2 :)
declare function dutil:get-wikidata-id-from-ana(
  $e as element()?
) as xs:string* {
  if (starts-with($e/@ana, "http://www.wikidata.org/entity/")) then
    substring($e/@ana, 32)
  else (
  )
};

declare function dutil:get-character-wikidata-id(
  $e as element()?
) as xs:string? {
  let $idno := $e/tei:idno[@type eq "wikidata"][matches(
    normalize-space(.),
    "^Q[1-9]\d*$"
  )]
  return if ($idno) then
    normalize-space($idno[1])
  else
    (: DEPRECATED: fallback to @ana — remove in v2 :)
    dutil:get-wikidata-id-from-ana($e)
};

(:~
 : Calculate meta data for a play.
 :
 : @param $corpusname
 : @param $playname
 :)
declare function dutil:get-play-info(
  $corpusname as xs:string,
  $playname as xs:string
) as map(*)? {
  let $doc := dutil:get-doc($corpusname, $playname)
  return if (not($doc)) then (
  ) else
    let $paths := dutil:filepaths($corpusname, $playname)
    let $sha := doc($paths?files?git)/git/sha/text()
    let $tei := $doc//tei:TEI
    let $id := dutil:get-dracor-id($tei)
    let $uri := $paths?uri
    let $titles := dutil:get-titles($tei)
    let $titlesEn := dutil:get-titles($tei, "en")
    let $source := dutil:get-source($tei)
    (:
     : only include the main bibliographic information of the original source,
     : excluding details on the digital copy used and licensing
     :)
    let $orig-source := $tei//tei:bibl[@type =
      "originalSource"][1]!functx:remove-elements-deep(
      .,
      ("*:relatedItem", "*:availability")
    )!normalize-space(.)
    let $speakers := dutil:distinct-speakers($doc//tei:body)
    let $lastone := $speakers[last()]

    let $segments := array
      {
        for $segment at $pos in dutil:get-segments($tei)
        let $heads := $segment/(
          ancestor::tei:div/tei:head, tei:head
        )!functx:remove-elements-deep(., ("*:note"))!normalize-space(.)
        let $speakers := dutil:distinct-speakers($segment)
        return map:merge(
          (
            map {"type": $segment/@type/string(), "number": $pos},
            if (count($heads)) then
              map {"title": string-join($heads, " | ")}
            else (
            ),
            if (count($speakers)) then
              map:entry(
                "speakers",
                array
                  {
                    for $sp in $speakers
                    return $sp
                  }
              )
            else (
            )
          )
        )
      }

    let $authors := dutil:get-authors($tei)
    let $editors := dutil:get-editors($tei)

    let $text-classes := dutil:get-text-classes($tei)

    let $years := dutil:get-years-iso($tei)
    let $premiere-date := dutil:get-premiere-date($tei)

    let $all-in-segment := $segments?*[?speakers = $lastone][1]?number
    let $all-in-index := $all-in-segment div count($segments?*)

    let $wikidata-id := dutil:get-play-wikidata-id($tei)

    let $relations := dutil:get-relations($corpusname, $playname)

    return map:merge(
      (
        map {
          "id": $id,
          "uri": $uri,
          "name": $playname,
          "corpus": $corpusname,
          "title": $titles?main,
          "authors":
            array
              {
                for $author in $authors
                return $author
              }
        },
        if (count($editors) > 0) then
          map:entry(
            "editors",
            array
              {
                for $editor in $editors
                return $editor
              }
          )
        else (
        ),
        map {
          "normalizedGenre": dutil:get-genre($text-classes),
          "libretto": $text-classes = "Libretto",
          "allInSegment": $all-in-segment,
          "allInIndex": $all-in-index,
          "characters":
            array
              {
                for $id in $speakers
                let $node := $doc//tei:particDesc//(
                  tei:person[@xml:id = $id] | tei:personGrp[@xml:id = $id]
                )
                let $name := $node/(
                  tei:persName | tei:name
                )[1]/normalize-space()
                let $sex := $node/@sex/string()
                let $gender := $node/@gender/string()
                let $role := $node/@role/string()
                let $isGroup := if ($node/name() eq "personGrp") then
                  true()
                else
                  false()
                let $wikidata-id := dutil:get-character-wikidata-id($node)
                return map:merge(
                  (
                    map {
                      "id": $id,
                      "name": $name,
                      "isGroup": $isGroup,
                      "sex":
                        if ($sex) then
                          $sex
                        else (
                        )
                    },
                    if ($gender) then
                      map:entry("gender", $gender)
                    else (
                    ),
                    if ($role) then
                      map:entry("role", $role)
                    else (
                    ),
                    if ($wikidata-id) then
                      map:entry("wikidataId", $wikidata-id)
                    else (
                    )
                  )
                )
              },
          "segments": $segments,
          "yearWritten": $years?written,
          "yearPremiered": $years?premiere,
          "yearPrinted": $years?print,
          "yearNormalized": xs:integer(dutil:get-normalized-year($tei))
        },
        if ($titlesEn?main) then
          map:entry("titleEn", $titlesEn?main)
        else (
        ),
        if ($titles?sub) then
          map:entry("subtitle", $titles?sub)
        else (
        ),
        if ($titlesEn?sub) then
          map:entry("subtitleEn", $titlesEn?sub)
        else (
        ),
        dutil:get-play-language($tei)!map:entry("language", .),
        if ($sha) then
          map:entry("commit", $sha)
        else (
        ),
        if ($wikidata-id) then
          map:entry("wikidataId", $wikidata-id)
        else (
        ),
        if ($orig-source) then
          map:entry("originalSource", $orig-source)
        else (
        ),
        if (count($source)) then
          map:entry("source", $source)
        else (
        ),
        if ($premiere-date) then
          map:entry("datePremiered", $premiere-date)
        else (
        ),
        if (count($relations)) then
          map:entry("relations", array { $relations })
        else (
        )
      )
    )
};

(:~
 : Turn the metadata a metrics service sends about itself into the object the
 : API returns. Values that are missing or empty are left out.
 :
 : @param $service Map with the keys service, version and networkx
 : @return Map with name, version and networkx, empty if name or version is
 : missing
 :)
declare function dutil:metrics-service($service as item()*) as map(*)? {
  if (count($service) eq 1 and $service instance of map(*)) then
    let $values := map:merge(
      for $key in ("service", "version", "networkx")
      let $value := $service($key)
      (: nested, as `and` doesn't guarantee its evaluation order :)
      return if (count($value) eq 1 and $value instance of xs:string) then
        if ($value ne "") then
          map:entry($key, $value)
        else (
        )
      else (
      )
    )
    return if (exists($values?service) and exists($values?version)) then
      map:merge(
        (
          map {"name": $values?service, "version": $values?version},
          if (exists($values?networkx)) then
            map:entry("networkx", $values?networkx)
          else (
          )
        )
      )
    else (
    )
  else (
  )
};

(:~
 : Retrieve metrics data for a play.
 :
 : @param $corpusname
 : @param $playname
 :)
declare function dutil:get-play-metrics(
  $corpusname as xs:string,
  $playname as xs:string
) {
  let $doc := dutil:get-doc($corpusname, $playname)
  return if (not($doc)) then (
  ) else
    let $tei := $doc//tei:TEI
    let $paths := dutil:filepaths($corpusname, $playname)
    let $metrics := doc($paths?files?metrics)//metrics

    let $id := dutil:get-dracor-id($tei)
    let $wikidata-id := dutil:get-play-wikidata-id($tei)
    let $sitelink-count := dutil:count-sitelinks($wikidata-id, $corpusname)

    let $nodes := array
      {
        for $n in $metrics/network/nodes/node
        return map:merge(
          (
            map:entry("id", $n/@id/string()),
            for $s in $n/*
            let $v := $s/text()
            return map:entry(
              $s/name(),
              if (xs:string(number($v)) != "NaN") then
                number($v)
              else
                $v
            )
          )
        )
      }

    let $network := $metrics/network
    let $service := dutil:metrics-service(
      map {
        "service": $network/@service/string(),
        "version": $network/@version/string(),
        "networkx": $network/@networkx/string()
      }
    )

    let $meta := map:merge(
      (
        map {
          "id": $id,
          "name": $playname,
          "corpus": $corpusname,
          "wikipediaLinkCount": $sitelink-count,
          "nodes": $nodes
        },
        if ($metrics/@updated) then
          map:entry("updated", $metrics/@updated/string())
        else (
        ),
        if (exists($service)) then
          map:entry("metricsService", $service)
        else (
        )
      )
    )

    let $networkmetrics := map:merge(
      for $e in $metrics/network/*[not(name() = "nodes")]
      let $v := if ($e/name() = "maxDegreeIds") then
        array { tokenize($e) }
      else
        $e/text()
      return map:entry(
        $e/name(),
        if (xs:string(number($v)) != "NaN") then
          number($v)
        else
          $v
      )
    )

    return map:merge(($meta, $networkmetrics))
};

(:~
 : Compile info about characters of a play.
 :
 : @param $corpusname
 : @param $playname
 :)
declare function dutil:characters-info(
  $corpusname as xs:string,
  $playname as xs:string
) as item()? {
  let $doc := dutil:get-doc($corpusname, $playname)
  return if (not($doc)) then (
  ) else
    let $tei := $doc//tei:TEI
    let $speakers := dutil:distinct-speakers($doc//tei:body)

    let $person-map := map:merge(
      for $p in $doc//tei:particDesc//(tei:person | tei:personGrp)
      return map:entry($p/@xml:id/string(), $p)
    )

    let $sps := $tei//tei:sp
    let $has-w := exists($sps//tei:w)

    let $sp-refs :=
      for $sp in $sps
      let $refs := tokenize(normalize-space($sp/@who), "\s+")[string-length(.) >
        1]
      let $words := if ($has-w) then
        count($sp//(tei:l | tei:p)//tei:w[not(ancestor::tei:stage)])
      else
        let $lines := $sp//(tei:p | tei:l)
        let $stripped := functx:remove-elements-deep(
          $lines,
          ("*:stage", "*:note")
        )
        let $txt := string-join($stripped/normalize-space(), " ")
        return count(tokenize($txt, "\W+")[not(. = "")])
      let $single := count($refs) eq 1
      for $ref in $refs
      return map {"id": substring($ref, 2), "words": $words, "single": $single}

    (: numOfSpeechActs preserves legacy semantics: only sp elements whose
       @who references exactly one speaker are counted (matches the old
       string equality `@who = '#id'`). :)
    let $speech-counts := map:merge(
      for $r in $sp-refs
      where $r?single
      let $id := $r?id
      group by $id
      return map:entry($id, count($r))
    )
    let $word-counts := map:merge(
      for $r in $sp-refs
      let $id := $r?id
      group by $id
      return map:entry($id, sum($r?words))
    )

    let $scene-counts := map:merge(
      for $segment in dutil:get-segments($tei)
      for $id in dutil:distinct-speakers($segment)
      group by $id
      return map:entry($id, count($segment))
    )

    let $metrics := doc(dutil:filepaths($corpusname, $playname)?files?metrics)
    let $metrics-map := map:merge(
      for $n in $metrics//node
      return map:entry($n/@id/string(), $n)
    )

    return array
      {
        for $id in $speakers
        let $node := $person-map($id)
        let $name := $node/(tei:persName | tei:name)[1]/normalize-space()
        let $sex := $node/@sex/string()
        let $gender := $node/@gender/string()
        let $role := $node/@role/string()
        let $isGroup := if ($node/name() eq "personGrp") then
          true()
        else
          false()
        let $metrics-node := $metrics-map($id)
        let $eigenvector := if ($metrics-node/eigenvector[text()]) then
          number($metrics-node/eigenvector)
        else
          0
        let $wikidata-id := dutil:get-character-wikidata-id($node)
        return map:merge(
          (
            map {
              "id": $id,
              "name": $name,
              "isGroup": $isGroup,
              "sex":
                if ($sex) then
                  $sex
                else (
                ),
              "numOfScenes": ($scene-counts($id), 0)[1],
              "numOfSpeechActs": ($speech-counts($id), 0)[1],
              "numOfWords": ($word-counts($id), 0)[1],
              "degree": $metrics-node/degree/xs:integer(.),
              "weightedDegree":
                if ($metrics-node/weightedDegree) then
                  $metrics-node/weightedDegree/xs:integer(.)
                else
                  0,
              "closeness": $metrics-node/closeness/number(.),
              "betweenness": $metrics-node/betweenness/number(.),
              "eigenvector": $eigenvector
            },
            if ($gender) then
              map:entry("gender", $gender)
            else (
            ),
            if ($role) then
              map:entry("role", $role)
            else (
            ),
            if ($wikidata-id) then
              map:entry("wikidataId", $wikidata-id)
            else (
            )
          )
        )
      }
};

declare function local:tokenize($idrefs as node()) as item()* {
  for $ref in normalize-space($idrefs) => tokenize("\s+") => distinct-values()
  where string-length($ref) > 1
  return substring($ref, 2)
};

(:~
 : Extract relations for a play.
 :
 : @param $corpusname
 : @param $playname
 :)
declare function dutil:get-relations(
  $corpusname as xs:string,
  $playname as xs:string
) as map(*)* {
  let $doc := dutil:get-doc($corpusname, $playname)
  let $listRel := $doc//tei:particDesc/tei:listPerson/tei:listRelation
  let $relations := (
    for $rel in $listRel/tei:relation[@mutual]
    let $ids := local:tokenize($rel/@mutual)
    for $source at $pos in $ids
    for $target in $ids
    where index-of($ids, $target) gt $pos
    return map {
      "directed": false(),
      "type": string($rel/@name),
      "source": $source,
      "target": $target
    },
    for $rel in $listRel/tei:relation[@active and @passive]
    for $source in local:tokenize($rel/@active)
    for $target in local:tokenize($rel/@passive)
    return map {
      "directed": true(),
      "type": string($rel/@name),
      "source": $source,
      "target": $target
    }
  )
  return $relations
};

(:~
 : Get info for plays having a character identified by Wikidata ID.
 :
 : @param $id Wikidata ID
 :)
declare function dutil:get-plays-with-character($id as xs:string) {
  (: DEPRECATED: remove $wd-uri and the @ana branches below in v2 :)
  let $wd-uri := "http://www.wikidata.org/entity/" || $id
  let $plays := collection($config:corpora-root)/tei:TEI[.//tei:particDesc//(
    tei:person | tei:personGrp
  )[tei:idno[@type eq "wikidata"][normalize-space(.) eq $id] or
    @ana eq $wd-uri]]
  return array
    {
      for $tei in $plays
      let $play-id := dutil:get-dracor-id($tei)
      let $titles := dutil:get-titles($tei)
      let $authors := dutil:get-authors($tei)
      let $character := (
        $tei//tei:particDesc//(tei:person | tei:personGrp)[tei:idno[@type eq
          "wikidata"][normalize-space(.) eq $id] or
          @ana eq $wd-uri]
      )[1]
      return map {
        "id": $play-id,
        "uri": dutil:play-uri($play-id),
        "title": $titles?main,
        "authors":
          array
            {
              for $author in $authors
              return $author?fullname
            },
        "characterId": $character/@xml:id/string(),
        "characterName":
          normalize-space($character/(tei:persName | tei:name)[1])
      }
    }
};

(:~
 : Get all characters with a Wikidata ID across all corpora, grouped by
 : QID, sorted by play count descending.
 :
 : Reads QIDs from <idno type="wikidata"> on tei:person and tei:personGrp,
 : with a deprecated fallback to @ana URIs (see dutil:get-character-wikidata-id).
 :)
declare function dutil:get-all-characters-with-wikidata-id() {
  let $tuples :=
    for $tei in collection($config:corpora-root)/tei:TEI
    let $play-id := dutil:get-dracor-id($tei)
    let $titles := dutil:get-titles($tei)
    let $author-names := array
      {
        for $a in dutil:get-authors($tei)
        return $a?fullname
      }
    for $c in $tei//tei:particDesc//(tei:person | tei:personGrp)
    let $q-id := dutil:get-character-wikidata-id($c)
    where $q-id
    return map {
      "q": $q-id,
      "pid": $play-id,
      "play":
        map {
          "id": $play-id,
          "uri": dutil:play-uri($play-id),
          "title": $titles?main,
          "authors": $author-names,
          "characterId": $c/@xml:id/string(),
          "characterName": normalize-space($c/(tei:persName | tei:name)[1])
        }
    }
  return array
    {
      for $t in $tuples
      let $q := $t?q
      group by $q
      let $plays :=
        for $u in $t
        let $pid := $u?pid
        group by $pid
        return ($u[1])?play
      let $count := count($plays)
      order by $count descending, $q ascending
      return map {"id": $q, "count": $count, "plays": array { $plays }}
    }
};

(:~
 : Escape string for use in CSV
 :
 : @param $string
 :)
declare function dutil:csv-escape($string as xs:string) as xs:string {
  replace($string, '"', '""')
(: replace($string, '\(', '((') :)
};

(:~
 : Translate DraCor ID to URL
 :
 : @param $id DraCor ID
 : @param $accept MIME type
 :)
declare function dutil:id-to-url($id as xs:string, $accept as xs:string*) {
  let $tei := dutil:get-play-by-id($id)

  return if ($tei) then
    let $paths := dutil:filepaths(base-uri($tei))
    let $corpus := $paths?corpusname
    let $play := $paths?playname
    let $url := $config:api-base || "/corpora/" || $corpus || "/plays/" || $play

    return if ($accept = "application/json") then
      $url
    else if ($accept = "application/rdf+xml") then
      $url || "/rdf"
    else
      $config:api-origin || "/" || $corpus || "/" || $play
  else (
  )
};

declare function local:create-corpus($name as xs:string, $xml as element()) {
  util:log-system-out("creating corpus"),
  util:log-system-out($xml),
  xmldb:store(
    xmldb:create-collection($config:corpora-root, $name),
    "corpus.xml",
    $xml
  )
};

(:~
 : Create new corpus collection from JSON
 :
 : @param $corpus Map with corpus description
 :)
declare function dutil:create-corpus($corpus as map(*)) {
  let $name := $corpus?name

  return if (not($name) or not($corpus?title)) then
    error(
      xs:QName("dutil:invalid-corpus-document"),
      "Missing corpus name or title"
    )
  else if (not(matches($name, "^[a-z]+$"))) then
    error(
      xs:QName("dutil:invalid-corpus-name"),
      "Invalid name '" ||
        $name ||
        "'. Only lower case ASCII letters are accepted"
    )
  else (
    let $exists := dutil:get-corpus($name)
    return if ($exists) then
      error(
        xs:QName("dutil:corpus-exists"),
        "Corpus with name '" || $name || "' already exists"
      )
    else
      let $xml := <teiHeader xmlns="http://www.tei-c.org/ns/1.0">
        <fileDesc>
          <titleStmt><title>{ $corpus?title }</title></titleStmt>
          <publicationStmt>
            <idno>{ $corpus?name }</idno>
            {
              if ($corpus?repository) then
                <ref target="{ $corpus?repository }" type="repo" />
              else (
              )
            }
          </publicationStmt>
        </fileDesc>
        {
          if ($corpus?description) then (
            <encodingDesc>
              <projectDesc>
                {
                  for $p in tokenize($corpus?description, "&#10;&#10;")
                  return <p>{ $p }</p>
                }
              </projectDesc>
            </encodingDesc>
          ) else (
          )
        }
      </teiHeader>
      return (local:create-corpus($name, $xml), $corpus)
  )
};

(:~
 : Create new corpus collection from corpus.xml document
 :
 : This function does not rely on the corpus document to be valid against the
 : DraCor schema. It stores the teiHeader root element of the document. From
 : deprecated dracorCorpus and teiCorpus documents it extracts the teiHeader
 : element and stores it as root element.
 :
 : @param $xml teiHeader element
 :)
declare function dutil:create-corpus-from-xml($xml as element()) {
  let $header := dutil:corpus-header(dutil:corpus-root($xml))[1]
  (: A document might (erroneously) have multiple idnos from which we extract
    the distinct values. Below we will throw an error if there is more than
    one unique name. :)
  let $name := distinct-values(
    $header//tei:publicationStmt/tei:idno[not(
      @type
    ) or (: DEPRECATED: drop support for <idno type="URI"> in v2 :)
      @type = "URI" and @xml:base = "https://dracor.org/"]
  )
  let $title := $header//tei:titleStmt/tei:title[1]/normalize-space()

  return if (not(dutil:corpus-root($xml))) then
    error(
      xs:QName("dutil:invalid-corpus-document"),
      "Unexpected root element " || dutil:qname-string($xml)
    )
  else if (not($header)) then
    error(
      xs:QName("dutil:invalid-corpus-document"),
      "Missing teiHeader element"
    )
  else if (count($name) > 1) then
    error(
      xs:QName("dutil:invalid-corpus-document"),
      "Multiple corpus names found"
    )
  else if (not($name) or not($title)) then
    error(
      xs:QName("dutil:invalid-corpus-document"),
      "Missing corpus name or title"
    )
  else if (not(matches($name, "^[a-z]+$"))) then
    error(
      xs:QName("dutil:invalid-corpus-name"),
      "Invalid name '" ||
        $name ||
        "'. Only lower case ASCII letters are accepted"
    )
  else
    let $exists := dutil:get-corpus($name)
    return if ($exists) then (
      error(
        xs:QName("dutil:corpus-exists"),
        "Corpus with name '" || $name || "' already exists"
      )
    ) else (
      local:create-corpus($name, $header), map {"name": $name, "title": $title}
    )
};

declare function local:record-sha(
  $collection as xs:string,
  $sha as xs:string
) as xs:string* {
  try {
    xmldb:store($collection, "git.xml", <git><sha>{ $sha }</sha></git>)
  } catch * { util:log-system-out($err:description) }
};

(:~
 : Write commit SHA to git.xml file for play
 :
 : @param $corpusname Corpus name
 : @param $play Play name
 : @return string* Path to git.xml file
 :)
declare function dutil:record-sha(
  $corpusname as xs:string,
  $playname as xs:string,
  $sha as xs:string
) as xs:string* {
  let $paths := dutil:filepaths($corpusname, $playname)
  return local:record-sha($paths?collections?play, $sha)
};

(:~
 : Write commit SHA to git.xml file for corpus
 :
 : @param $corpusname Corpus name
 : @return string* Path to git.xml file
 :)
declare function dutil:record-sha(
  $corpusname as xs:string,
  $sha as xs:string
) as xs:string* {
  let $collection := $config:corpora-root || "/" || $corpusname
  return local:record-sha($collection, $sha)
};

declare function local:remove-sha($collection as xs:string) {
  if (doc-available($collection || "/git.xml")) then (
    util:log-system-out("Removing git.xml for " || $collection),
    xmldb:remove($collection, "git.xml")
  ) else (
  )
};

(:~
 : Remove corpus git.xml file
 :
 : @param $corpusname Corpus name
 : @return string* Path to git.xml file
 :)
declare function dutil:remove-corpus-sha(
  $corpusname as xs:string
) as xs:string* {
  let $collection := $config:corpora-root || "/" || $corpusname
  return local:remove-sha($collection)
};

(:~
 : Remove play git.xml file
 :
 : @param $corpusname Corpus name
 : @param $playname Play name
 :)
declare function dutil:remove-sha(
  $corpusname as xs:string,
  $playname as xs:string
) {
  let $collection := $config:corpora-root ||
    "/" ||
    $corpusname ||
    "/" ||
    $playname
  return local:remove-sha($collection)
};

declare function local:network-graph($doc as document-node()) as map(*) {
  let $speakers := dutil:distinct-speakers($doc//tei:body)
  let $segments := <segments>
    {
      for $seg in dutil:get-segments($doc//tei:TEI)
      return <sgm>
        {
          for $id in dutil:distinct-speakers($seg)
          return <spkr>{ $id }</spkr>
        }
      </sgm>
    }
  </segments>
  let $links := map:merge(
    for $spkr in $speakers
    let $cooccurences := $segments//sgm[spkr = $spkr]/spkr/text()
    return map:entry($spkr, distinct-values($cooccurences)[. != $spkr])
  )
  return map {"speakers": $speakers, "segments": $segments, "links": $links}
};

(:~
 : Build network data for a play as CSV.
 :
 : @param $doc Play TEI document
 : @result CSV string
 :)
declare function dutil:networkdata-csv($doc as document-node()) as xs:string {
  let $graph := local:network-graph($doc)
  let $speakers := $graph?speakers
  let $segments := $graph?segments
  let $links := $graph?links
  let $rows :=
    for $spkr at $pos in $speakers
    for $cooc in $links($spkr)
    where index-of($speakers, $cooc)[1] gt $pos
    let $weight := $segments//sgm[spkr = $spkr][spkr = $cooc] => count()
    return string-join(($spkr, "Undirected", $cooc, $weight), ",")
  return string-join(("Source,Type,Target,Weight", $rows, ""), "&#10;")
};

(:~
 : Build a map of spoken word counts per speaker ID in a single pass.
 :
 : Uses tei:w elements when present (direct children of tei:body only),
 : otherwise tokenizes text excluding stage directions and notes.
 :
 : @param $doc Play TEI document
 : @param $ids Speaker IDs to include in the map
 : @result map of speaker ID to word count
 :)
declare function dutil:word-count-map(
  $doc as document-node(),
  $ids as xs:string*
) as map(*) {
  if (exists($doc//tei:body/tei:sp//tei:w)) then
    map:merge(
      for $sp in $doc//tei:body//tei:sp
      let $wc := count($sp//(tei:l | tei:p)//tei:w[not(ancestor::tei:stage)])
      for $who in tokenize($sp/@who)[starts-with(., "#")]!substring(., 2)
      where $who = $ids
      group by $who
      return map:entry($who, sum($wc))
    )
  else
    map:merge(
      for $sp in $doc//tei:body//tei:sp
      let $wc := count(
        tokenize(
          string-join(
            $sp//(tei:l | tei:p)//text()[not(ancestor::tei:stage)][not(
              ancestor::tei:note
            )],
            " "
          ),
          "\W+"
        )[not(. = "")]
      )
      for $who in tokenize($sp/@who)[starts-with(., "#")]!substring(., 2)
      where $who = $ids
      group by $who
      return map:entry($who, sum($wc))
    )
};

(:~
 : Build GEXF node elements for a play's characters, including word counts.
 :
 : @param $doc Play TEI document
 : @param $characters Sequence of character maps (from dutil:get-play-info)
 : @result Sequence of GEXF node elements
 :)
declare function dutil:gexf-nodes(
  $doc as document-node(),
  $characters as item()*
) as element()* {
  let $wc-map := dutil:word-count-map($doc, $characters?id)
  for $n in $characters
  let $id := $n?id
  let $label := $n?name
  let $sex := $n?sex
  let $group := if ($n?isGroup) then
    1
  else
    0
  let $wc := ($wc-map($id), 0)[1]
  return <node
    xmlns="http://www.gexf.net/1.2draft"
    id="{ $id }"
    label="{ $label }"
  >
    <attvalues>
      <attvalue for="person-group" value="{ $group }" />
      <attvalue for="number-of-words" value="{ $wc }" />
      {
        if ($sex) then
          <attvalue for="sex" value="{ $sex }" />
        else (
        )
      }
    </attvalues>
  </node>
};

(:~
 : Build network data for a play as GEXF.
 :
 : @param $doc Play TEI document
 : @param $corpusname Corpus name
 : @param $playname Play name
 : @result GEXF root element
 :)
declare function dutil:networkdata-gexf(
  $doc as document-node(),
  $corpusname as xs:string,
  $playname as xs:string
) as element() {
  let $graph := local:network-graph($doc)
  let $speakers := $graph?speakers
  let $segments := $graph?segments
  let $links := $graph?links
  let $info := dutil:get-play-info($corpusname, $playname)
  let $authors := string-join($info?authors?*?name, " · ")
  let $title := $info?title
  let $nodes := dutil:gexf-nodes($doc, $info?characters?*)
  let $edges :=
    for $spkr at $pos in $speakers
    for $cooc in $links($spkr)
    where index-of($speakers, $cooc)[1] gt $pos
    let $weight := $segments//sgm[spkr = $spkr][spkr = $cooc] => count()
    return <edge
      xmlns="http://www.gexf.net/1.2draft"
      id="{ $spkr }|{ $cooc }"
      source="{ $spkr }"
      target="{ $cooc }"
      weight="{ $weight }" />
  return <gexf xmlns="http://www.gexf.net/1.2draft" version="1.2">
    <meta>
      <creator>dracor.org</creator>
      <description>{ $authors }: { $title }</description>
    </meta>
    <graph defaultedgetype="undirected" mode="static">
      <attributes class="node" mode="static">
        <attribute id="sex" title="Sex" type="string" />
        <attribute id="person-group" title="Person group" type="boolean" />
        <attribute
          id="number-of-words"
          title="Number of spoken words"
          type="integer" />
      </attributes>
      <nodes>{ $nodes }</nodes>
      <edges>{ $edges }</edges>
    </graph>
  </gexf>
};

(:~
 : Build network data for a play as GraphML.
 :
 : @param $doc Play TEI document
 : @param $corpusname Corpus name
 : @param $playname Play name
 : @result GraphML root element
 :)
declare function dutil:networkdata-graphml(
  $doc as document-node(),
  $corpusname as xs:string,
  $playname as xs:string
) as element() {
  let $graph := local:network-graph($doc)
  let $speakers := $graph?speakers
  let $segments := $graph?segments
  let $links := $graph?links
  let $info := dutil:get-play-info($corpusname, $playname)
  let $wc-map := dutil:word-count-map($doc, $info?characters?*?id)
  let $edges :=
    for $spkr at $pos in $speakers
    for $cooc in $links($spkr)
    where index-of($speakers, $cooc)[1] gt $pos
    let $weight := $segments//sgm[spkr = $spkr][spkr = $cooc] => count()
    return <edge
      xmlns="http://graphml.graphdrawing.org/xmlns"
      id="{ $spkr }|{ $cooc }"
      source="{ $spkr }"
      target="{ $cooc }"
    ><data key="weight">{ $weight }</data></edge>
  return <graphml xmlns="http://graphml.graphdrawing.org/xmlns">
    <key attr.name="label" attr.type="string" for="node" id="label" />
    <key attr.name="Edge Label" attr.type="string" for="edge" id="edgelabel" />
    <key attr.name="weight" attr.type="double" for="edge" id="weight" />
    <key attr.name="Sex" attr.type="string" for="node" id="sex" />
    <key
      attr.name="Person group"
      attr.type="boolean"
      for="node"
      id="person-group" />
    <key
      attr.name="Number of spoken words"
      attr.type="int"
      for="node"
      id="number-of-words" />
    <graph edgedefault="undirected">
      {
        for $n in $info?characters?*
        let $id := $n?id
        let $label := $n?name
        let $sex := $n?sex
        let $wc := ($wc-map($id), 0)[1]
        return <node xmlns="http://graphml.graphdrawing.org/xmlns" id="{ $id }">
          <data key="label">{ $label }</data>
          {
            if ($sex) then
              <data key="sex">{ $sex }</data>
            else (
            )
          }
          <data key="person-group">
            {
              if ($n?isGroup) then
                "true"
              else
                "false"
            }
          </data>
          <data key="number-of-words">{ $wc }</data>
        </node>
      }
      { $edges }
    </graph>
  </graphml>
};
