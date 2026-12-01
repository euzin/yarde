#!/bin/sh
# The data volume's root is root-owned and holds lost+found; OpenSearch runs as uid 1000 and
# refuses to run as root. Prepare a subdirectory as root, then drop privileges.
mkdir -p /usr/share/opensearch/data/nodes
chown -R 1000:1000 /usr/share/opensearch/data/nodes
exec chroot --userspec=1000:1000 / /usr/share/opensearch/opensearch-docker-entrypoint.sh "$@"
