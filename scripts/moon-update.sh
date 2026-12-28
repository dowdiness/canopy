#!/bin/sh
# `moon update` with two retries: the registry CDN fails intermittently (#467).
for delay in 5 10; do
  moon update && exit 0
  echo "moon-update: failed, retrying in ${delay}s" >&2
  sleep "$delay"
done
exec moon update
