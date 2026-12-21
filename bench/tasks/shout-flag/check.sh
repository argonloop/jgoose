#!/bin/sh
[ "$(sh greet.sh Ana)" = "hello Ana" ] && [ "$(sh greet.sh --shout Ana)" = "HELLO ANA" ]
