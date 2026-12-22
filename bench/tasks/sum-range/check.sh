#!/bin/sh
[ "$(sh sum.sh 10)" = 55 ] && [ "$(sh sum.sh 1)" = 1 ] && [ "$(sh sum.sh 0)" = 0 ]
