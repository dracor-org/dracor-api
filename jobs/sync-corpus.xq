xquery version "3.1";

import module namespace queue = "http://dracor.org/ns/exist/v1/queue" at "../modules/queue.xqm";
import module namespace sync = "http://dracor.org/ns/exist/v1/sync" at "../modules/sync.xqm";

declare variable $local:corpusname external;

(: number of the retry, 0 for a regular sync :)
declare variable $local:attempt external := "0";

let $attempt := xs:integer($local:attempt)
let $synced := try { sync:corpus($local:corpusname) } catch * {
  util:log-system-out(
    "Sync of corpus " || $local:corpusname || " failed: " || $err:description
  ),
  false()
}
return if ($synced) then (
) else if (queue:retry-allowed($attempt)) then
  queue:sync-corpus($local:corpusname, $attempt + 1)
else
  util:log-system-out(
    "Sync of corpus " ||
      $local:corpusname ||
      " failed " ||
      $attempt + 1 ||
      " times, giving up"
  )
