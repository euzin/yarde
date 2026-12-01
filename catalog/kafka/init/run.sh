#!/bin/sh
# The data volume mounts over /var/lib/kafka, hiding the image's pre-created data dir;
# recreate it before handing off to the stock entrypoint.
mkdir -p /var/lib/kafka/data
exec /etc/confluent/docker/run
