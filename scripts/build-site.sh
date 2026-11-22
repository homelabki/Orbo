#!/bin/sh
# Assemble the GitHub Pages site: landing page at /, the demo UI at /demo/.
#   build-site.sh <demo-dist> <landing-dir> <out-dir>
set -eu
demo=$1; landing=$2; out=$3
rm -rf "$out"; mkdir -p "$out/demo"
cp -R "$landing/site/." "$out/"
cp -R "$demo/." "$out/demo/"
touch "$out/.nojekyll"
