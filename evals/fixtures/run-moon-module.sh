#!/bin/sh
if [ "$1" = --help ]; then echo 'usage: run-moon-module.sh check <module-dir>'; exit; fi
[ "$1" = check ] && [ -f "$2/moon.mod" ] || { echo "Module root not found: $2"; exit 1; }
cat .receipt
