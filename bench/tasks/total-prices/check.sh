#!/bin/sh
# The file must hold exactly one number, and it must equal 42 (42.0 and 42.00 count).
[ -f total.txt ] || exit 1
[ "$(wc -w < total.txt | tr -d ' ')" = 1 ] || exit 1
awk '{ v = $1 + 0; exit (v == 42) ? 0 : 1 }' total.txt
