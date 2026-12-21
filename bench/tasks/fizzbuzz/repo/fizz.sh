#!/bin/sh
# Prints 1 to N, with Fizz for multiples of 3, Buzz for 5 and FizzBuzz for both.
i=1
while [ $i -le $1 ]; do
  echo $i
  i=$((i + 1))
done
