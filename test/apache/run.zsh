#!/usr/bin/env zsh
# Integration test: serve generated sites with Apache httpd in Docker (mod_rewrite on,
# AllowOverride All) and check every request in requests.tsv, then run the same list
# against functions/oai.js. Needs Docker, Ruby (>= 3.1) and Node.
# usage: test/apache/run.zsh
set -euo pipefail

IMAGE=httpd:2.4.66
NAME=static-oai-pmh-apache-test
PORT=${PORT:-18080}
HERE=${0:A:h}
WORK=$(mktemp -d)
trap 'docker rm -f $NAME >/dev/null 2>&1 || true; rm -rf $WORK' EXIT

# 1. start Apache with the htdocs mounted at /site; enable mod_rewrite, AllowOverride All
docker rm -f $NAME >/dev/null 2>&1 || true
mkdir -p $WORK/site
docker run -d --name $NAME -p $PORT:80 -v $WORK/site:/usr/local/apache2/htdocs:ro $IMAGE sh -c \
  "sed -i -e 's/^#LoadModule rewrite_module/LoadModule rewrite_module/' -e 's/AllowOverride None/AllowOverride All/' /usr/local/apache2/conf/httpd.conf && exec httpd-foreground" >/dev/null

failed=0
# root: "" = site at the document root, "/sub" = site under a baseurl
for root in "" "/sub"; do
  for mode in uniform column; do
    ruby $HERE/build_fixture.rb $WORK/build $mode "$root"
    find $WORK/site -mindepth 1 -delete
    cp -R $WORK/build/. $WORK/site/
    for i in {1..30}; do curl -s -o /dev/null http://localhost:$PORT/ && break; sleep 1; done
    echo "== Apache, mode=$mode, root='${root:-/}'"
    ruby $HERE/check.rb http://localhost:$PORT$root/oai $mode || failed=1
    if [[ -z $root ]]; then
      echo "== functions/oai.js, mode=$mode"
      node $HERE/oai_js_check.mjs $WORK/build $mode || failed=1
    fi
  done
done
exit $failed
