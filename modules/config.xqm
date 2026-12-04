xquery version "3.1";

(:~
 : A set of helper functions to access the application context from
 : within a module.
 :)
module namespace config = "http://dracor.org/ns/exist/v1/config";

declare namespace templates = "http://exist-db.org/xquery/templates";
declare namespace repo = "http://exist-db.org/xquery/repo";
declare namespace expath = "http://expath.org/ns/pkg";

(:
    Determine the application root collection from the current module load path.
 :)
declare variable $config:app-root := (
  let $rawPath := system:get-module-load-path()
  (: strip the xmldb: part :)
  let $modulePath := if (starts-with($rawPath, "xmldb:exist://")) then
    if (starts-with($rawPath, "xmldb:exist://embedded-eXist-server")) then
      substring($rawPath, 36)
    else if (starts-with($rawPath, "xmldb:exist://null")) then
      substring($rawPath, 19)
    else
      substring($rawPath, 15)
  else
    $rawPath
  (: jobs are run from the jobs collection :)
  return if (contains($modulePath, "/modules")) then
    substring-before($modulePath, "/modules")
  else
    replace($modulePath, "/jobs/?$", "")
);

declare variable $config:dracor-root := "/db/dracor";

declare variable $config:corpora-root := $config:dracor-root || "/corpora";

declare variable $config:webhook-root := $config:dracor-root || "/webhook";

declare variable $config:file := $config:dracor-root || "/config-v1.xml";

declare variable $config:secrets-file := $config:dracor-root || "/secrets.xml";

(:
  The base URL under which the REST API is hosted.

  FIXME: This should be determined dynamically using request:get-*() functions.
  However the request object doesn't seem to be available in a RESTXQ context.
 :)
declare variable $config:api-base := doc(
  $config:file
)//api-base/normalize-space();

(: scheme and authority of the API base, e.g. https://dracor.org :)
declare variable $config:api-origin := replace(
  $config:api-base,
  "^(https?://[^/]+).*$",
  "$1"
);

(:
  The base of DraCor identifier URIs. Identifiers of plays and corpora are
  formed by appending the play ID or corpus name. For now they are the same on
  all dracor.org servers (production, staging, development), so the default
  https://dracor.org/id only needs to be changed for installations publishing
  their own corpora. This is an interim default until the discussion on
  canonical vs. per-environment identifiers is settled, see
  https://github.com/dracor-org/dracor-api/discussions/391

  A trailing slash in the configured value is ignored.
 :)
declare variable $config:id-base := replace(
  (doc($config:file)//id-base/normalize-space()[.], "https://dracor.org/id")[1],
  "/+$",
  ""
);

(:~
 : Delay in seconds before a sync job runs after a change (default 10, set
 : from DRACOR_SYNC_DELAY by post-install.xq)
 :)
declare variable $config:sync-delay as xs:integer := (
  doc(
    $config:file
  )//sync-delay/normalize-space()[. castable as xs:integer]!xs:integer(.),
  10
)[1];

declare variable $config:webhook-secret := doc(
  $config:secrets-file
)//gh-webhook/normalize-space();

declare variable $config:fuseki-pw := doc(
  $config:secrets-file
)//fuseki/normalize-space();

(: optional token for the GitHub API, raises its rate limit :)
declare variable $config:gh-token := doc(
  $config:secrets-file
)//gh-token/normalize-space();

(: the directory path in corpus repos where the TEI files reside :)
declare variable $config:corpus-repo-prefix := "tei";

declare variable $config:repo-descriptor := doc(
  concat($config:app-root, "/repo.xml")
)/repo:meta;

declare variable $config:expath-descriptor := doc(
  concat($config:app-root, "/expath-pkg.xml")
)/expath:package;

declare variable $config:fuseki-server := doc(
  $config:file
)//services/fuseki/normalize-space();

(: without a trailing slash, which makes the service redirect every request :)
declare variable $config:metrics-server := xs:anyURI(
  replace(doc($config:file)//services/metrics/normalize-space(), "/+$", "")
);

(:~
 : The Wikidata IDs for text classification currently recognized as text class
 : codes in DraCor.
 :
 : See also https://dracor-org.github.io/dracor-schema/#section-genre,
 : https://dracor-org.github.io/dracor-schema/#play_genre_normalized
 :)
declare variable $config:wd-text-classes := map {
  "Q40831": "Comedy",
  "Q80930": "Tragedy",
  "Q192881": "Tragicomedy",
  "Q1050848": "Satyr play",
  "Q131084": "Libretto"
};

(:~
 : Resolve the given path using the current application context.
 : If the app resides in the file system,
 :)
declare function config:resolve($relPath as xs:string) {
  if (starts-with($config:app-root, "/db")) then
    doc(concat($config:app-root, "/", $relPath))
  else
    doc(concat("file://", $config:app-root, "/", $relPath))
};

(:~
 : Returns the repo.xml descriptor for the current application.
 :)
declare function config:repo-descriptor() as element(repo:meta) {
  $config:repo-descriptor
};

(:~
 : Returns the expath-pkg.xml descriptor for the current application.
 :)
declare function config:expath-descriptor() as element(expath:package) {
  $config:expath-descriptor
};

declare %templates:wrap function config:app-title(
  $node as node(),
  $model as map(*)
) as text() {
  $config:expath-descriptor/expath:title/text()
};

declare function config:app-meta(
  $node as node(),
  $model as map(*)
) as element()* {
  <meta
    xmlns="http://www.w3.org/1999/xhtml"
    content="{ $config:repo-descriptor/repo:description/text() }"
    name="description" />,
  for $author in $config:repo-descriptor/repo:author
  return <meta
    xmlns="http://www.w3.org/1999/xhtml"
    content="{ $author/text() }"
    name="creator" />
};

(:~
 : For debugging: generates a table showing all properties defined
 : in the application descriptors.
 :)
declare function config:app-info($node as node(), $model as map(*)) {
  let $expath := config:expath-descriptor()
  let $repo := config:repo-descriptor()
  return <table class="app-info">
    <tr><td>app collection:</td><td>{ $config:app-root }</td></tr>
    {
      for $attr in ($expath/@*, $expath/*, $repo/*)
      return <tr><td>{ node-name($attr) }:</td><td>{ $attr/string() }</td></tr>
    }
    <tr>
      <td>Controller:</td>
      <td>{ request:get-attribute("$exist:controller") }</td>
    </tr>
  </table>
};
