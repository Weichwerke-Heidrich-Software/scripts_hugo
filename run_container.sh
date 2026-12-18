#!/bin/bash

# This script builds and runs the Hugo site inside a Docker container, making it available on
# localhost:80. The container port is taken from the image's EXPOSE (e.g. 80 for nginx, 8080 for
# the non-root Docker Hardened Image nginx).

set -e

cd "$(git rev-parse --show-toplevel)"

repo_name=$(basename "$PWD")

docker build -t ${repo_name}:latest -f Dockerfile .

container_port=$(docker image inspect ${repo_name}:latest \
    --format '{{range $port, $_ := .Config.ExposedPorts}}{{$port}} {{end}}' | awk '{print $1}')
container_port=${container_port%/*}
container_port=${container_port:-80}

docker run --rm --detach -p 80:${container_port} --name ${repo_name}-container ${repo_name}:latest
