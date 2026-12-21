#!/bin/sh
! grep -rq old_name --include="*.sh" . &&
[ "$(sh main.sh)" = ok ] &&
[ "$(sh extra.sh)" = fine ] &&
sh -c '. ./lib.sh && print_ok' | grep -qx ok
