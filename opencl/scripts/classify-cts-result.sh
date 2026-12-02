#!/usr/bin/env bash
set -euo pipefail
if [[ $# != 3 || ! $3 =~ ^[0-9]+$ ]]; then
    printf 'usage: classify-cts-result.sh CTS_COMMAND CASE EXIT_STATUS <RESULT.json\n' >&2
    exit 64
fi
jq -rs --arg command "$1" --arg name "$2" --arg status "$3" '
    if length != 1 or (.[0] | type) != "object" then "invalid"
    elif .[0].cmd != $command then "invalid"
    else .[0].results as $results |
        if ($results | type) != "object" then "invalid"
        elif $results[$name] == "pass" and $status == "0" and
             ($results | keys) == [$name] then "pass"
        elif $results[$name] == "skip" and $status == "0" and
             ($results | all(. == "skip")) then "skip"
        elif $results[$name] == "fail" and $status == "1" and
             ($results | all(. == "fail")) then "fail"
        else "invalid" end
    end
'
