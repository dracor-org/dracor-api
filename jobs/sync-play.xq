xquery version "3.1";

import module namespace queue = "http://dracor.org/ns/exist/v1/queue" at "../modules/queue.xqm";
import module namespace sync = "http://dracor.org/ns/exist/v1/sync" at "../modules/sync.xqm";

declare variable $local:corpusname external;

declare variable $local:playname external;

(: number of the retry, 0 for a regular sync :)
declare variable $local:attempt external := "0";

let $name := $local:corpusname || "/" || $local:playname
let $attempt := xs:integer($local:attempt)
let $synced := try { sync:play($local:corpusname, $local:playname) } catch * {
  util:log-system-out("Sync of " || $name || " failed: " || $err:description),
  false()
}
return if ($synced) then (
) else if (queue:retry-allowed($attempt)) then
  queue:sync-play($local:corpusname, $local:playname, $attempt + 1)
else
  util:log-system-out(
    "Sync of " || $name || " failed " || $attempt + 1 || " times, giving up"
  )
