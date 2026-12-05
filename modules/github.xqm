xquery version "3.1";

(:~
 : Module providing functions to communicate with GitHub repository.
 :)
module namespace gh = "http://dracor.org/ns/exist/v1/github";

import module namespace config = "http://dracor.org/ns/exist/v1/config" at "config.xqm";

(:~
 : Analyze repository URL
 :
 : If the URL is recognized as Github URL a map providing account name, repo
 : name and branch name is returned. The branch name is extracted from a
 : fragment if available, otherwise it defaults to "main".
 :
 : @param $url Repository URL
 : @return map
 :)
declare function gh:parse-repo-url($url as xs:string) as map(*)? {
  let $regex :=
  "^https://github\.com/([-_a-zA-Z0-9]+)/([-_a-zA-Z0-9]+)(?:\.git)?(?:#([-_a-zA-Z0-9]+))?$"
  let $match := analyze-string($url, $regex)
  let $account := $match//fn:group[@nr = 1]/string()
  let $repo := $match//fn:group[@nr = 2]/string()
  let $branch := $match//fn:group[@nr = 3]/string()

  return if ($match//fn:match) then
    map {
      "host": "https://github.com",
      "account": $account,
      "reponame": $repo,
      "branch":
        if ($branch) then
          $branch
        else
          "main"
    }
  else (
  )
};

(:~
 : Send a GET request to the GitHub API
 :
 : @param $url API URL
 : @param $token Token to authenticate with, if any
 : @return Response as returned by hc:send-request
 :)
declare function local:api-get(
  $url as xs:string,
  $token as xs:string?
) as item()+ {
  hc:send-request(
    <hc:request href="{ $url }" method="get">
      {
        if ($token) then
          <hc:header name="Authorization" value="Bearer { $token }" />
        else (
        )
      }
    </hc:request>
  )
};

(:~
 : Describe an exceeded rate limit of the GitHub API
 :
 : Besides the primary limit (no requests left until x-ratelimit-reset)
 : GitHub has secondary limits, reported with retry-after.
 :
 : @param $response Response as returned by hc:send-request
 : @return Description, empty if no rate limit was exceeded
 :)
declare function local:rate-limit-info($response as item()+) as xs:string? {
  let $header := function ($name) {
    $response[1]/hc:header[lower-case(@name) = $name]/@value/string()
  }
  let $retry-after := $header("retry-after")[. castable as xs:integer]
  let $reset := $header("x-ratelimit-reset")[. castable as xs:integer]
  let $limited := $response[1]/@status = ("403", "429") and
    ($header("x-ratelimit-remaining") = "0" or exists($retry-after))
  return if ($limited) then
    "GitHub API rate limit exceeded" ||
      (
        if ($retry-after) then
          ", retry after " || $retry-after || " s"
        else
          $reset!(
            ", resets at " ||
              xs:dateTime("1970-01-01T00:00:00Z") +
                xs:dayTimeDuration("PT" || . || "S")
          )
      ) ||
      (
        if ($config:gh-token) then
          ""
        else
          "; store a token as gh-token in secrets.xml or set GITHUB_TOKEN to raise the limit"
      )
  else (
  )
};

declare function local:get-head-sha($repo as map(*)) as xs:string* {
  let $ref-url := "https://api.github.com/repos/" ||
    $repo?account ||
    "/" ||
    $repo?reponame ||
    "/git/refs/heads/" ||
    $repo?branch
  let $response := local:api-get($ref-url, $config:gh-token)
  (: an expired or revoked token mustn't keep corpora from being loaded :)
  let $response := if ($response[1]/@status = "401" and $config:gh-token) then (
    util:log-system-out(
      "GitHub rejected the token (gh-token in secrets.xml), retrying without it"
    ),
    local:api-get($ref-url, ())
  ) else
    $response
  let $status := string($response[1]/@status)
  return if ($status = "200") then
    ($response[2] => util:base64-decode() => parse-json())?object?sha
  else
    util:log-system-out(
      "Failed to fetch " ||
        $ref-url ||
        " Status: " ||
        $status ||
        local:rate-limit-info($response)!(" (" || . || ")")
    )
};

(:~
 : Get commit hash of HEAD of a repository
 :
 : @param $url Repository URL
 : @return Commit hash
 :)
declare function gh:get-head-sha($url as xs:string) as xs:string* {
  let $repo := gh:parse-repo-url($url)
  return if (count($repo)) then
    local:get-head-sha($repo)
  else (
    util:log-system-out("Not a github repo? " || $url)
  )
};

(:~
 : Get URL to the ZIP archive for the HEAD of a repo and its commit hash
 :
 : @param $url Repository URL
 : @return Map
 :)
declare function gh:get-archive($url as xs:string) as map(*)* {
  let $repo := gh:parse-repo-url($url)
  return if (count($repo)) then
    let $sha := local:get-head-sha($repo)
    return if ($sha) then
      map {
        "sha": $sha,
        "url":
          $repo?host ||
            "/" ||
            $repo?account ||
            "/" ||
            $repo?reponame ||
            "/archive/" ||
            $sha ||
            ".zip"
      }
    else (
    )
  else (
    util:log-system-out("Not a github repo? " || $url)
  )
};
