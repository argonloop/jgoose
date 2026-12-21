#!/bin/sh
# total.txt must hold exactly one plain number, and it must equal 42 (42.0 and 42.00 count).
[ -f total.txt ] || exit 1
[ "$(wc -w < total.txt | tr -d ' ')" = 1 ] || exit 1
tr -d ' \n\r' < total.txt | grep -Eqx '[0-9]+([.][0-9]+)?' || exit 1
awk '{ exit ($1 + 0 == 42) ? 0 : 1 }' total.txt
