xquery version "3.1";

(:~
 : DraCor implementation of the Open Archives Initiative Protocol for Metadata
 : Harvesting (OAI-PMH) 2.0
 :
 : See https://www.openarchives.org/OAI/openarchivesprotocol.html
 :
 : The items of the repository are the DraCor corpora, one record per corpus.
 : Records are disseminated as Dublin Core (`oai_dc`) and as CMDI 1.2 (`cmdi`)
 : using the CLARIN collection profile, so that the corpora can be harvested
 : by the CLARIN Virtual Language Observatory (VLO).
 :
 : The datestamp of a record is the newest modification time of the documents
 : in the corpus collection, so it changes whenever the corpus is (re)loaded
 : or a play is added or updated through the API or a webhook. It does not
 : change when only the code generating the records changes, or when a play is
 : deleted and no other document is modified, so incremental harvests (`from`)
 : miss such changes; with one record per corpus a full harvest is cheap.
 : Conversely, a fresh deployment that reloads the corpora resets all
 : datestamps.
 :
 : The repository identifier in the OAI identifiers (`oai:dracor.org:ger`) is
 : the host of the API base URL, so that production and staging publish
 : different identifiers.
 :
 : Identifiers and datestamps are determined for all corpora on each request;
 : the remaining metadata, which requires scanning the plays, only for the
 : records returned.
 :
 : The languages of a corpus are taken from `langUsage` in its corpus.xml or,
 : if there is none, derived from the languages of its plays and ordered by the
 : number of plays. They are normalized to ISO 639-3.
 :
 : The repository supports neither sets nor deleted records, and with one
 : record per corpus no flow control (resumption tokens) is needed.
 :
 : Known limitation: arguments not defined by OAI-PMH (e.g. `foo=bar`) are
 : ignored instead of being answered with `badArgument`. RESTXQ only passes the
 : declared parameters, and eXist provides no request object in a RESTXQ
 : context to list the others.
 :)
module namespace dpmh = "http://dracor.org/ns/exist/v1/oai-pmh";

declare namespace rest = "http://exquery.org/ns/restxq";
declare namespace http = "http://expath.org/ns/http-client";
declare namespace output = "http://www.w3.org/2010/xslt-xquery-serialization";
declare namespace tei = "http://www.tei-c.org/ns/1.0";
declare namespace xsi = "http://www.w3.org/2001/XMLSchema-instance";
declare namespace oai = "http://www.openarchives.org/OAI/2.0/";
declare namespace oai_dc = "http://www.openarchives.org/OAI/2.0/oai_dc/";
declare namespace dc = "http://purl.org/dc/elements/1.1/";
declare namespace cmd = "http://www.clarin.eu/cmd/1";
declare namespace cmdp = "http://www.clarin.eu/cmd/1/profiles/clarin.eu:cr1:p_1345561703620";

import module namespace config = "http://dracor.org/ns/exist/v1/config" at "config.xqm";
import module namespace dutil = "http://dracor.org/ns/exist/v1/util" at "util.xqm";
import module namespace iso639 = "http://dracor.org/ns/exist/v1/iso639" at "iso639.xqm";

declare variable $dpmh:base-url := $config:api-base || "/oai";

declare variable $dpmh:repository-name := "DraCor – Drama Corpora Project";

declare variable $dpmh:admin-email := "info@dracor.org";

(: host of the API base, e.g. dracor.org or staging.dracor.org :)
declare variable $dpmh:repository-id := replace(
  $config:api-base,
  "^https?://([^/:]+).*$",
  "$1"
);

(: prefix of OAI identifiers, e.g. oai:dracor.org: :)
declare variable $dpmh:id-prefix := "oai:" || $dpmh:repository-id || ":";

declare variable $dpmh:granularity := "YYYY-MM-DDThh:mm:ssZ";

declare variable $dpmh:cmdi-profile := "clarin.eu:cr1:p_1345561703620";

declare variable $dpmh:formats := map {
  "oai_dc":
    map {
      "schema": "http://www.openarchives.org/OAI/2.0/oai_dc.xsd",
      "namespace": "http://www.openarchives.org/OAI/2.0/oai_dc/"
    },
  "cmdi":
    map {
      "schema": "https://infra.clarin.eu/CMDI/1.x/xsd/cmd-envelop.xsd",
      "namespace": "http://www.clarin.eu/cmd/1"
    }
};

(: arguments allowed for each verb (besides `verb` itself) :)
declare variable $dpmh:verbs := map {
  "Identify": (),
  "ListMetadataFormats": ("identifier"),
  "ListSets": ("resumptionToken"),
  "ListIdentifiers":
    ("metadataPrefix", "from", "until", "set", "resumptionToken"),
  "ListRecords": ("metadataPrefix", "from", "until", "set", "resumptionToken"),
  "GetRecord": ("identifier", "metadataPrefix")
};

declare variable $dpmh:arguments := (
  "verb",
  "identifier",
  "metadataPrefix",
  "from",
  "until",
  "set",
  "resumptionToken"
);

(:
 : --------------------
 : Helpers
 : --------------------
 :)

(:~
 : Format a dateTime as UTC datestamp, e.g. 2026-11-06T10:15:00Z
 :)
declare function dpmh:utc($dt as xs:dateTime) as xs:string {
  format-dateTime(
    adjust-dateTime-to-timezone($dt, xs:dayTimeDuration("PT0S")),
    "[Y0001]-[M01]-[D01]T[H01]:[m01]:[s01]Z"
  )
};

(:~
 : Strip the Markdown links and emphasis produced by dutil:get-corpus-info
 : from a description.
 :)
declare function dpmh:plain-text($text as xs:string) as xs:string {
  $text
    => replace("\[([^\]]*)\]\(([^)]*)\)", "$1 ($2)")
    => replace("\*\*([^*]*)\*\*", "$1")
};

(:~
 : Name of a corpus from its corpus.xml (as in dutil:get-corpus-info)
 :)
declare function dpmh:corpus-name($corpus as element()) as xs:string? {
  dutil:corpus-header($corpus)//tei:publicationStmt/tei:idno[not(@type) or
    (@type = "URI" and @xml:base = "https://dracor.org/")][1]/string()
};

(:~
 : Header information of a corpus: name, OAI identifier, datestamp and the
 : corpus element. Cheap to compute, unlike dpmh:record-info().
 :)
declare function dpmh:header-info($corpus as element()) as map(*)? {
  let $name := dpmh:corpus-name($corpus)
  return if ($name) then
    map {
      "name": $name,
      "identifier": $dpmh:id-prefix || $name,
      "datestamp": dpmh:datestamp($corpus),
      "corpus": $corpus
    }
  else (
  )
};

(:~
 : Header information of all corpora, ordered by name.
 :)
declare function dpmh:headers() as map(*)* {
  for $info in dutil:corpora()!dpmh:header-info(.)
  order by $info?name
  return $info
};

(:~
 : Add the information needed for the metadata of a record to the header
 : information of a corpus.
 :)
declare function dpmh:record-info($header as map(*)) as map(*) {
  let $corpus := $header?corpus
  return map:merge(
    (
      (: the API reports the languages as encoded, OAI-PMH in ISO 639-3 :)
      map:remove(dutil:get-corpus-info($corpus), "languages"),
      $header,
      map:entry("languages", dpmh:languages($corpus)),
      map:entry("description-lang", dpmh:description-lang($corpus)),
      dpmh:temporal-coverage($corpus)!map:entry("temporal-coverage", .),
      dpmh:doi($corpus)!map:entry("doi", .)
    )
  )
};

(:~
 : Language of the corpus description taken from `projectDesc` in corpus.xml.
 : All descriptions are currently English and none declares a language, so
 : `en` is assumed unless `projectDesc` has an `xml:lang`.
 :)
declare function dpmh:description-lang($corpus as element()) as xs:string {
  (
    dutil:corpus-header(
      $corpus
    )/tei:encodingDesc/tei:projectDesc/@xml:lang[normalize-space()]!string(),
    "en"
  )[1]
};

(:~
 : Concept DOI of a corpus from `publicationStmt/idno[@type="DOI"]` in
 : corpus.xml (see dracor-org/dracor-schema#207), as bare DOI without resolver
 : or `doi:` prefix. The type is matched case-insensitively until the schema
 : decision is made.
 :)
declare function dpmh:doi($corpus as element()) as xs:string? {
  let $idno := dutil:corpus-header(
    $corpus
  )//tei:publicationStmt/tei:idno[lower-case(@type) eq
    "doi"][normalize-space()][1]
  return $idno!replace(
    normalize-space(.),
    "^(https?://(dx\.)?doi\.org/|doi:)",
    "",
    "i"
  )
};

(:~
 : Temporal coverage of a corpus: the earliest and the latest normalized year
 : (`yearNormalized`) of its plays, as `start/end` (e.g. `1797/1890`), or a
 : single year if they are the same. The values are the plain `yearNormalized`
 : values as the API returns them elsewhere, not ISO 8601 years: they are not
 : zero-padded, and years before the common era are negative without a year 0
 : (e.g. `-472/-316`). `dc:coverage` takes free text.
 :)
declare function dpmh:temporal-coverage($corpus as element()) as xs:string? {
  let $years := collection(
    util:collection-name($corpus)
  )/tei:TEI!dutil:get-normalized-year(.)
  let $min := min($years)
  let $max := max($years)
  return if (empty($years)) then (
  ) else if ($min eq $max) then
    string($min)
  else
    $min || "/" || $max
};

(:~
 : ISO 639-3 codes of the languages of a corpus. If `langUsage` in corpus.xml
 : declares languages, these are used in document order and the languages of
 : the plays are ignored. Otherwise the languages of the plays are used, the
 : most frequent first. Unrecognized codes are skipped; if none of the
 : `langUsage` codes is recognized, the languages of the plays are used.
 :)
declare function dpmh:languages($corpus as element()) as xs:string* {
  let $declared := dutil:get-corpus-languages($corpus)!iso639:to-639-3(.)
  return if (exists($declared)) then
    for $code at $i in $declared
    where not($code = subsequence($declared, 1, $i - 1))
    return $code
  else
    let $codes := collection(
      util:collection-name($corpus)
    )/tei:TEI!dutil:get-play-language(.)!iso639:to-639-3(.)
    for $code in distinct-values($codes)
    order by count($codes[. eq $code]) descending, $code
    return $code
};

(:~
 : Datestamp of a corpus: the newest modification time of the documents in its
 : collection (as in api:info). Unlike git.xml, which is deleted when a play
 : is changed through the API or a webhook delivery fails, this cannot go
 : backwards when the corpus changes.
 :)
declare function dpmh:datestamp($corpus as element()) as xs:string {
  let $dt := max(
    for $doc in collection(util:collection-name($corpus))
    let $uri := document-uri($doc)
    return xmldb:last-modified(
      replace($uri, "/[^/]+$", ""),
      tokenize($uri, "/")[last()]
    )
  )
  return dpmh:utc($dt)
};

(:~
 : Parse a from/until argument.
 :
 : @return map with the dateTime ("value") and granularity ("day" or
 : "seconds"), or empty sequence if the argument is not a valid UTCdatetime
 :)
declare function dpmh:parse-date(
  $value as xs:string,
  $until as xs:boolean
) as map(*)? {
  if (
    matches($value, "^\d{4}-\d{2}-\d{2}$") and $value castable as xs:date
  ) then
    map {
      "value":
        xs:dateTime(
          $value ||
            (
              if ($until) then
                "T23:59:59Z"
              else
                "T00:00:00Z"
            )
        ),
      "granularity": "day"
    }
  else if (
    matches($value, "^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$") and
      $value castable as xs:dateTime
  ) then
    map {"value": xs:dateTime($value), "granularity": "seconds"}
  else (
  )
};

(:
 : --------------------
 : Response building
 : --------------------
 :)

(:~
 : Wrap the verb specific content into the OAI-PMH response envelope.
 :
 : @param $args Map of request arguments; empty for badVerb and badArgument
 : errors, in which case the request element must not carry attributes.
 : @param $content Verb element or error elements
 :)
declare function dpmh:response(
  $args as map(*),
  $content as element()*
) as element(oai:OAI-PMH) {
  <OAI-PMH
    xmlns="http://www.openarchives.org/OAI/2.0/"
    xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"
    xsi:schemaLocation="http://www.openarchives.org/OAI/2.0/ http://www.openarchives.org/OAI/2.0/OAI-PMH.xsd"
  >
    <responseDate>{ dpmh:utc(current-dateTime()) }</responseDate>
    <request>
      {
        for $key in map:keys($args)
        order by index-of($dpmh:arguments, $key)
        return attribute {$key} { $args($key) }
      }
      { $dpmh:base-url }
    </request>
    { $content }
  </OAI-PMH>
};

declare function dpmh:error(
  $code as xs:string,
  $message as xs:string
) as element(oai:error) {
  <error xmlns="http://www.openarchives.org/OAI/2.0/" code="{ $code }">
    { $message }
  </error>
};

declare function dpmh:header($corpus as map(*)) as element(oai:header) {
  <header xmlns="http://www.openarchives.org/OAI/2.0/">
    <identifier>{ $corpus?identifier }</identifier>
    <datestamp>{ $corpus?datestamp }</datestamp>
  </header>
};

declare function dpmh:record(
  $corpus as map(*),
  $prefix as xs:string
) as element(oai:record) {
  <record xmlns="http://www.openarchives.org/OAI/2.0/">
    { dpmh:header($corpus) }
    <metadata>
      {
        if ($prefix = "cmdi") then
          dpmh:cmdi($corpus)
        else
          dpmh:oai-dc($corpus)
      }
    </metadata>
  </record>
};

(:~
 : URLs related to a corpus
 :)
declare function dpmh:links($corpus as map(*)) as map(*) {
  let $name := $corpus?name
  (:
    A branch may be given as fragment, e.g. https://github.com/org/repo#main.
    A trailing slash or .git would break the /tree and /archive links.
  :)
  let $repo := $corpus?repository!(
    replace(., "#.*$", "") => replace("/+$", "") => replace("\.git$", "")
  )
  let $branch := $corpus?repository[contains(., "#")]!substring-after(., "#")
  (: link the loaded commit, or else at least the loaded branch :)
  let $ref := ($corpus?commit, $branch)[.][1]
  let $sha := $corpus?commit
  let $is-github := starts-with($repo, "https://github.com/")
  return map {
    "uri": dutil:corpus-uri($name),
    "doi": $corpus?doi!("https://doi.org/" || .),
    "landing-page": $config:api-origin || "/" || $name,
    "api": $config:api-base || "/corpora/" || $name,
    "api-metadata": $config:api-base || "/corpora/" || $name || "/metadata",
    "dts":
      $config:api-base ||
        "/dts/collection?id=" ||
        encode-for-uri(dutil:corpus-uri($name)),
    "repository":
      if ($repo and $ref and $is-github) then
        $repo || "/tree/" || $ref
      else
        $repo,
    "zip":
      if ($repo and $sha and $is-github) then
        $repo || "/archive/" || $sha || ".zip"
      else (
      )
  }
};

(:
 : --------------------
 : Metadata formats
 : --------------------
 :)

(:~
 : Dublin Core record of a corpus
 :)
declare function dpmh:oai-dc($corpus as map(*)) as element(oai_dc:dc) {
  let $links := dpmh:links($corpus)
  return <oai_dc:dc
    xmlns:dc="http://purl.org/dc/elements/1.1/"
    xmlns:oai_dc="http://www.openarchives.org/OAI/2.0/oai_dc/"
    xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"
    xsi:schemaLocation="http://www.openarchives.org/OAI/2.0/oai_dc/ http://www.openarchives.org/OAI/2.0/oai_dc.xsd"
  >
    <dc:title>{ $corpus?title }</dc:title>
    <dc:title>{ $corpus?acronym }</dc:title>
    <dc:publisher>DraCor</dc:publisher>
    {
      if ($corpus?description) then
        <dc:description xml:lang="{ $corpus?description-lang }">
          { dpmh:plain-text($corpus?description) }
        </dc:description>
      else (
      )
    }
    <dc:type>Collection</dc:type>
    <dc:type>Text</dc:type>
    { $corpus?languages!<dc:language>{ . }</dc:language> }
    { $corpus?temporal-coverage!<dc:coverage>{ . }</dc:coverage> }
    <dc:format>application/tei+xml</dc:format>
    { $links?doi!<dc:identifier>{ . }</dc:identifier> }
    <dc:identifier>{ $links?uri }</dc:identifier>
    <dc:identifier>{ $links?landing-page }</dc:identifier>
    {
      for $rel in ($links?repository, $links?api)
      return <dc:relation>{ $rel }</dc:relation>
    }
    {
      if ($corpus?commit) then
        <dc:description xml:lang="en">
          { "Version: Git commit " || $corpus?commit }
        </dc:description>
      else (
      )
    }
    {
      for $rights in ($corpus?licence, $corpus?licenceUrl)
      return <dc:rights>{ $rights }</dc:rights>
    }
  </oai_dc:dc>
};

(:~
 : CMDI 1.2 record of a corpus using the CLARIN collection profile
 : (clarin.eu:cr1:p_1345561703620)
 :)
declare function dpmh:cmdi($corpus as map(*)) as element(cmd:CMD) {
  let $links := dpmh:links($corpus)
  let $self := $dpmh:base-url ||
    "?verb=GetRecord&amp;metadataPrefix=cmdi&amp;identifier=" ||
    encode-for-uri($corpus?identifier)
  return <cmd:CMD
    xmlns:cmd="http://www.clarin.eu/cmd/1"
    xmlns:cmdp="http://www.clarin.eu/cmd/1/profiles/clarin.eu:cr1:p_1345561703620"
    xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"
    CMDVersion="1.2"
    xsi:schemaLocation="http://www.clarin.eu/cmd/1 https://infra.clarin.eu/CMDI/1.x/xsd/cmd-envelop.xsd http://www.clarin.eu/cmd/1/profiles/clarin.eu:cr1:p_1345561703620 https://catalog.clarin.eu/ds/ComponentRegistry/rest/registry/1.x/profiles/clarin.eu:cr1:p_1345561703620/xsd"
  >
    <cmd:Header>
      <cmd:MdCreator>DraCor API</cmd:MdCreator>
      <cmd:MdCreationDate>
        { substring($corpus?datestamp, 1, 10) }
      </cmd:MdCreationDate>
      <cmd:MdSelfLink>{ $self }</cmd:MdSelfLink>
      <cmd:MdProfile>{ $dpmh:cmdi-profile }</cmd:MdProfile>
      <cmd:MdCollectionDisplayName>
        { $corpus?acronym }
      </cmd:MdCollectionDisplayName>
    </cmd:Header>
    <cmd:Resources>
      <cmd:ResourceProxyList>
        <cmd:ResourceProxy id="{ $corpus?name }-landing-page">
          <cmd:ResourceType mimetype="text/html">LandingPage</cmd:ResourceType>
          <cmd:ResourceRef>{ $links?landing-page }</cmd:ResourceRef>
        </cmd:ResourceProxy>
        {
          if ($links?zip) then
            <cmd:ResourceProxy id="{ $corpus?name }-tei-zip">
              <cmd:ResourceType
                mimetype="application/zip"
              >Resource</cmd:ResourceType>
              <cmd:ResourceRef>{ $links?zip }</cmd:ResourceRef>
            </cmd:ResourceProxy>
          else (
          )
        }
        {
          (: the DOI identifies the corpus archived on Zenodo (all versions) :)
          if ($links?doi) then
            <cmd:ResourceProxy id="{ $corpus?name }-doi">
              <cmd:ResourceType mimetype="text/html">Resource</cmd:ResourceType>
              <cmd:ResourceRef>{ $links?doi }</cmd:ResourceRef>
            </cmd:ResourceProxy>
          else (
          )
        }
        <cmd:ResourceProxy id="{ $corpus?name }-api-metadata">
          <cmd:ResourceType
            mimetype="application/json"
          >Resource</cmd:ResourceType>
          <cmd:ResourceRef>{ $links?api-metadata }</cmd:ResourceRef>
        </cmd:ResourceProxy>
        {
          if ($links?repository) then
            <cmd:ResourceProxy id="{ $corpus?name }-repository">
              <cmd:ResourceType mimetype="text/html">Resource</cmd:ResourceType>
              <cmd:ResourceRef>{ $links?repository }</cmd:ResourceRef>
            </cmd:ResourceProxy>
          else (
          )
        }
      </cmd:ResourceProxyList>
      <cmd:JournalFileProxyList />
      <cmd:ResourceRelationList />
    </cmd:Resources>
    <cmd:Components>
      <cmdp:collection>
        <cmdp:CollectionInfo>
          <cmdp:Name>{ $corpus?acronym }</cmdp:Name>
          <cmdp:Title>{ $corpus?title }</cmdp:Title>
          <cmdp:Owner>DraCor</cmdp:Owner>
          {
            for $code in $corpus?languages
            return <cmdp:ISO639>
              <cmdp:iso-639-3-code>{ $code }</cmdp:iso-639-3-code>
            </cmdp:ISO639>
          }
          <cmdp:Modality><cmdp:Modality>Written</cmdp:Modality></cmdp:Modality>
          {
            if ($corpus?description) then
              <cmdp:Description>
                <cmdp:Description xml:lang="{ $corpus?description-lang }">
                  { dpmh:plain-text($corpus?description) }
                </cmdp:Description>
              </cmdp:Description>
            else (
            )
          }
        </cmdp:CollectionInfo>
        <cmdp:License>
          {
            (: a licence without URL is linked to the repository instead :)
            if ($corpus?licence) then (
              <cmdp:DistributionType>public</cmdp:DistributionType>,
              <cmdp:LicenseName>{ $corpus?licence }</cmdp:LicenseName>,
              <cmdp:LicenseURL>
                {
                  (
                    $corpus?licenceUrl, $links?repository, $links?landing-page
                  )[1]
                }
              </cmdp:LicenseURL>
            ) else (
              <cmdp:DistributionType>unspecified</cmdp:DistributionType>,
              <cmdp:LicenseName>
                { "unspecified, see repository" }
              </cmdp:LicenseName>,
              <cmdp:LicenseURL>
                { ($links?repository, $links?landing-page)[1] }
              </cmdp:LicenseURL>
            )
          }
        </cmdp:License>
        <cmdp:Contact>
          <cmdp:Email>{ $dpmh:admin-email }</cmdp:Email>
          <cmdp:Organisation>DraCor</cmdp:Organisation>
          <cmdp:Website>https://dracor.org</cmdp:Website>
        </cmdp:Contact>
        <cmdp:WebReference>
          <cmdp:Website>{ $links?landing-page }</cmdp:Website>
          <cmdp:Description
            xml:lang="en"
          >Corpus page on DraCor</cmdp:Description>
        </cmdp:WebReference>
        {
          if ($links?doi) then
            <cmdp:WebReference>
              <cmdp:Website>{ $links?doi }</cmdp:Website>
              <cmdp:Description xml:lang="en">
                { "Archived versions on Zenodo (concept DOI)" }
              </cmdp:Description>
            </cmdp:WebReference>
          else (
          )
        }
        {
          if ($links?repository) then
            <cmdp:WebReference>
              <cmdp:Website>{ $links?repository }</cmdp:Website>
              <cmdp:Description xml:lang="en">
                {
                  "Source repository" ||
                    (
                      if ($corpus?commit) then
                        " at commit " || $corpus?commit
                      else
                        ""
                    )
                }
              </cmdp:Description>
            </cmdp:WebReference>
          else (
          )
        }
        <cmdp:WebReference>
          <cmdp:Website>{ $links?api }</cmdp:Website>
          <cmdp:Description xml:lang="en">DraCor API</cmdp:Description>
        </cmdp:WebReference>
        <cmdp:WebReference>
          <cmdp:Website>{ $links?dts }</cmdp:Website>
          <cmdp:Description xml:lang="en">
            { "Distributed Text Services (DTS) collection" }
          </cmdp:Description>
        </cmdp:WebReference>
      </cmdp:collection>
    </cmd:Components>
  </cmd:CMD>
};

(:
 : --------------------
 : Verbs
 : --------------------
 :)

declare function dpmh:identify($args as map(*)) as element(oai:OAI-PMH) {
  let $datestamps := dpmh:headers()!?datestamp
  let $earliest := (
    min($datestamps!xs:dateTime(.))!dpmh:utc(.), "1970-01-01T00:00:00Z"
  )[1]
  return dpmh:response(
    $args,
    <Identify xmlns="http://www.openarchives.org/OAI/2.0/">
      <repositoryName>{ $dpmh:repository-name }</repositoryName>
      <baseURL>{ $dpmh:base-url }</baseURL>
      <protocolVersion>2.0</protocolVersion>
      <adminEmail>{ $dpmh:admin-email }</adminEmail>
      <earliestDatestamp>{ $earliest }</earliestDatestamp>
      <deletedRecord>no</deletedRecord>
      <granularity>{ $dpmh:granularity }</granularity>
      {
        (: the oai-identifier scheme requires a domain name :)
        if (
          matches(
            $dpmh:repository-id,
            "^[a-zA-Z][a-zA-Z0-9\-]*(\.[a-zA-Z][a-zA-Z0-9\-]*)+$"
          )
        ) then
          <description>
            <oai-identifier
              xmlns="http://www.openarchives.org/OAI/2.0/oai-identifier"
              xsi:schemaLocation="http://www.openarchives.org/OAI/2.0/oai-identifier http://www.openarchives.org/OAI/2.0/oai-identifier.xsd"
            >
              <scheme>oai</scheme>
              <repositoryIdentifier>
                { $dpmh:repository-id }
              </repositoryIdentifier>
              <delimiter>:</delimiter>
              <sampleIdentifier>{ $dpmh:id-prefix }ger</sampleIdentifier>
            </oai-identifier>
          </description>
        else (
        )
      }
    </Identify>
  )
};

declare function dpmh:list-metadata-formats(
  $args as map(*)
) as element(oai:OAI-PMH) {
  if (
    map:contains($args, "identifier") and empty(dpmh:corpus($args?identifier))
  ) then
    dpmh:response(
      $args,
      dpmh:error("idDoesNotExist", "Unknown identifier: " || $args?identifier)
    )
  else
    dpmh:response(
      $args,
      <ListMetadataFormats xmlns="http://www.openarchives.org/OAI/2.0/">
        {
          for $prefix in ("oai_dc", "cmdi")
          return <metadataFormat>
            <metadataPrefix>{ $prefix }</metadataPrefix>
            <schema>{ $dpmh:formats($prefix)?schema }</schema>
            <metadataNamespace>
              { $dpmh:formats($prefix)?namespace }
            </metadataNamespace>
          </metadataFormat>
        }
      </ListMetadataFormats>
    )
};

declare function dpmh:list-sets($args as map(*)) as element(oai:OAI-PMH) {
  if (map:contains($args, "resumptionToken")) then
    dpmh:response(
      $args,
      dpmh:error("badResumptionToken", "Invalid resumption token")
    )
  else
    dpmh:response(
      $args,
      dpmh:error("noSetHierarchy", "This repository does not support sets")
    )
};

(:~
 : ListIdentifiers and ListRecords
 :)
declare function dpmh:list(
  $verb as xs:string,
  $args as map(*)
) as element(oai:OAI-PMH) {
  let $from := $args?from!dpmh:parse-date(., false())
  let $until := $args?until!dpmh:parse-date(., true())
  return if (map:contains($args, "resumptionToken")) then
    if (map:size($args) gt 2) then
      dpmh:response(
        map {},
        dpmh:error("badArgument", "resumptionToken is an exclusive argument")
      )
    else
      dpmh:response(
        $args,
        dpmh:error("badResumptionToken", "Invalid resumption token")
      )
  else if (empty($args?metadataPrefix)) then
    dpmh:response(
      map {},
      dpmh:error("badArgument", "Missing argument: metadataPrefix")
    )
  else if (map:contains($args, "from") and empty($from)) then
    dpmh:response(map {}, dpmh:error("badArgument", "Invalid date: from"))
  else if (map:contains($args, "until") and empty($until)) then
    dpmh:response(map {}, dpmh:error("badArgument", "Invalid date: until"))
  else if (
    exists($from) and exists($until) and $from?granularity ne $until?granularity
  ) then
    dpmh:response(
      map {},
      dpmh:error("badArgument", "from and until must have the same granularity")
    )
  else if (
    exists($from) and exists($until) and $from?value gt $until?value
  ) then
    dpmh:response(
      map {},
      dpmh:error("badArgument", "from must not be later than until")
    )
  else if (not(map:contains($dpmh:formats, $args?metadataPrefix))) then
    dpmh:response(
      $args,
      dpmh:error(
        "cannotDisseminateFormat",
        "Unsupported metadata format: " || $args?metadataPrefix
      )
    )
  else if (map:contains($args, "set")) then
    dpmh:response(
      $args,
      dpmh:error("noSetHierarchy", "This repository does not support sets")
    )
  else
    let $headers := dpmh:headers()[(
      empty($from) or xs:dateTime(?datestamp) ge $from?value
    ) and
      (empty($until) or xs:dateTime(?datestamp) le $until?value)]
    return if (empty($headers)) then
      dpmh:response(
        $args,
        dpmh:error("noRecordsMatch", "No records match the request")
      )
    else if ($verb = "ListIdentifiers") then
      dpmh:response(
        $args,
        <ListIdentifiers xmlns="http://www.openarchives.org/OAI/2.0/">
          { $headers!dpmh:header(.) }
        </ListIdentifiers>
      )
    else
      dpmh:response(
        $args,
        <ListRecords xmlns="http://www.openarchives.org/OAI/2.0/">
          { $headers!dpmh:record-info(.)!dpmh:record(., $args?metadataPrefix) }
        </ListRecords>
      )
};

declare function dpmh:get-record($args as map(*)) as element(oai:OAI-PMH) {
  if (empty($args?identifier) or empty($args?metadataPrefix)) then
    dpmh:response(
      map {},
      dpmh:error(
        "badArgument",
        "GetRecord requires the arguments identifier and metadataPrefix"
      )
    )
  else
    let $corpus := dpmh:corpus($args?identifier)
    return if (empty($corpus)) then
      dpmh:response(
        $args,
        dpmh:error("idDoesNotExist", "Unknown identifier: " || $args?identifier)
      )
    else if (not(map:contains($dpmh:formats, $args?metadataPrefix))) then
      dpmh:response(
        $args,
        dpmh:error(
          "cannotDisseminateFormat",
          "Unsupported metadata format: " || $args?metadataPrefix
        )
      )
    else
      dpmh:response(
        $args,
        <GetRecord xmlns="http://www.openarchives.org/OAI/2.0/">
          { dpmh:record(dpmh:record-info($corpus), $args?metadataPrefix) }
        </GetRecord>
      )
};

(:~
 : Header information of the corpus with the given OAI identifier
 :)
declare function dpmh:corpus($identifier as xs:string) as map(*)? {
  if (starts-with($identifier, $dpmh:id-prefix)) then
    dutil:get-corpus(
      substring-after($identifier, $dpmh:id-prefix)
    )[1]!dpmh:header-info(.)
  else (
  )
};

(:~
 : Validate the arguments and dispatch the request to the verb.
 :)
declare function dpmh:handle(
  $verb as xs:string*,
  $identifier as xs:string*,
  $metadata-prefix as xs:string*,
  $from as xs:string*,
  $until as xs:string*,
  $set as xs:string*,
  $resumption-token as xs:string*
) as element(oai:OAI-PMH) {
  let $given := map {
    "identifier": $identifier,
    "metadataPrefix": $metadata-prefix,
    "from": $from,
    "until": $until,
    "set": $set,
    "resumptionToken": $resumption-token
  }
  let $repeated := map:keys($given)[count($given(.)) gt 1]
  return if (count($verb) gt 1) then
    dpmh:response(map {}, dpmh:error("badVerb", "Repeated verb argument"))
  else if (empty($verb) or not(map:contains($dpmh:verbs, $verb))) then
    dpmh:response(
      map {},
      dpmh:error(
        "badVerb",
        if (empty($verb)) then
          "Missing verb argument"
        else
          "Illegal verb: " || $verb
      )
    )
  else if (exists($repeated)) then
    dpmh:response(
      map {},
      dpmh:error(
        "badArgument",
        "Repeated argument: " || string-join($repeated, ", ")
      )
    )
  else
    let $args := map:merge(
      (
        map:entry("verb", $verb),
        for $key in map:keys($given)
        where exists($given($key))
        return map:entry($key, $given($key))
      )
    )
    let $illegal := map:keys($args)[not(. = ("verb", $dpmh:verbs($verb)))]
    return if (exists($illegal)) then
      dpmh:response(
        map {},
        dpmh:error(
          "badArgument",
          "Illegal argument for " ||
            $verb ||
            ": " ||
            string-join($illegal, ", ")
        )
      )
    else
      switch ($verb)
        case "Identify" return
          dpmh:identify($args)
        case "ListMetadataFormats" return
          dpmh:list-metadata-formats($args)
        case "ListSets" return
          dpmh:list-sets($args)
        case "GetRecord" return
          dpmh:get-record($args)
        default return
          dpmh:list($verb, $args)
};

(:~
 : Response headers keeping caches from storing OAI-PMH responses
 :
 : The `responseDate` must be the time the response was generated, so no
 : response may be served from a cache. nginx ignores `Cache-Control` from the
 : API but doesn't cache responses with a zero X-Accel-Expires header (which it
 : doesn't pass on to the client); `Cache-Control` covers other caches.
 :)
declare function dpmh:no-cache() as element() {
  <rest:response>
    <http:response>
      <http:header name="Cache-Control" value="no-store" />
      <http:header name="X-Accel-Expires" value="0" />
    </http:response>
  </rest:response>
};

(:
 : --------------------
 : Endpoints
 : --------------------
 :)

(:~
 : OAI-PMH endpoint (GET)
 :)
declare
  %rest:GET
  %rest:path("/v1/oai")
  %rest:query-param("verb", "{$verb}")
  %rest:query-param("identifier", "{$identifier}")
  %rest:query-param("metadataPrefix", "{$metadata-prefix}")
  %rest:query-param("from", "{$from}")
  %rest:query-param("until", "{$until}")
  %rest:query-param("set", "{$set}")
  %rest:query-param("resumptionToken", "{$resumption-token}")
  %output:method("xml")
  %output:media-type("text/xml")
function dpmh:oai-get(
  $verb as xs:string*,
  $identifier as xs:string*,
  $metadata-prefix as xs:string*,
  $from as xs:string*,
  $until as xs:string*,
  $set as xs:string*,
  $resumption-token as xs:string*
) {
  dpmh:no-cache(),
  dpmh:handle(
    $verb,
    $identifier,
    $metadata-prefix,
    $from,
    $until,
    $set,
    $resumption-token
  )
};

(:~
 : OAI-PMH endpoint (POST with application/x-www-form-urlencoded body)
 :)
declare
  %rest:POST
  %rest:path("/v1/oai")
  %rest:form-param("verb", "{$verb}")
  %rest:form-param("identifier", "{$identifier}")
  %rest:form-param("metadataPrefix", "{$metadata-prefix}")
  %rest:form-param("from", "{$from}")
  %rest:form-param("until", "{$until}")
  %rest:form-param("set", "{$set}")
  %rest:form-param("resumptionToken", "{$resumption-token}")
  %output:method("xml")
  %output:media-type("text/xml")
function dpmh:oai-post(
  $verb as xs:string*,
  $identifier as xs:string*,
  $metadata-prefix as xs:string*,
  $from as xs:string*,
  $until as xs:string*,
  $set as xs:string*,
  $resumption-token as xs:string*
) {
  dpmh:no-cache(),
  dpmh:handle(
    $verb,
    $identifier,
    $metadata-prefix,
    $from,
    $until,
    $set,
    $resumption-token
  )
};
