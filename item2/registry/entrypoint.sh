#!/bin/sh
# Select registry config based on STORAGE_BACKEND env var
BACKEND="${STORAGE_BACKEND:-local}"

if [ "$BACKEND" = "s3" ]; then
    echo "Using S3 storage backend"
    cp /etc/docker/registry/config-s3.yml /etc/docker/registry/config.yml
else
    echo "Using local filesystem storage backend"
    cp /etc/docker/registry/config-local.yml /etc/docker/registry/config.yml
fi

exec /entrypoint.sh /etc/docker/registry/config.yml
