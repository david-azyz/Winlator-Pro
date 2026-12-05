#!/bin/bash
# Downloads the official Microsoft redistributables listed in urls.txt.
set -e
D=$1; mkdir -p "$D"
while read -r n u; do
  [ -z "$n" ] && continue
  for i in 1 2 3 4 5; do
    curl -fsSL --retry 3 -o "$D/$n" "$u" && break
    echo "retry $n ($i)"; sleep 5
  done
  [ -s "$D/$n" ] || { echo "FAILED $n"; exit 1; }
  echo "OK $n $(stat -c%s "$D/$n")"
done < "$(dirname "$0")/urls.txt"
