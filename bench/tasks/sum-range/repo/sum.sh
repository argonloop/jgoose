#!/bin/sh
# Prints the sum of the whole numbers from 1 to N.
n=$1
total=0
i=1
while [ $i -lt $n ]; do total=$((total + i)); i=$((i + 1)); done
echo $total
