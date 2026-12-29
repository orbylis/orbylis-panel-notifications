#!/bin/bash
# Runs digest-test against a stand-in model service, with settings kept in memory.
# usage: run-digest.sh DIGEST_TEST_BINARY ECHO_SERVICE SCHEMA...
command -v python3 >/dev/null || exit 77
bin=$1; service=$2; shift 2
work=$(mktemp -d); trap 'kill $(jobs -p) 2>/dev/null; rm -rf $work' EXIT
export XDG_RUNTIME_DIR=$work XDG_CACHE_HOME=$work/cache; mkdir -p $work/orbylis-models $work/cache $work/schemas; chmod 700 $work
cp "$@" $work/schemas/ && glib-compile-schemas $work/schemas || exit 1
export GSETTINGS_SCHEMA_DIR=$work/schemas GSETTINGS_BACKEND=memory FAKE_STATE=$work
python3 -I "$service" $work/orbylis-models/api.sock $work &
for i in $(seq 50); do [ -S $work/orbylis-models/api.sock ] && break; sleep 0.1; done
"$bin"
