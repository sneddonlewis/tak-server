#!/bin/bash

# Always use new style docker compose command over `docker-compose`
DOCKER_COMPOSE="docker compose"

$DOCKER_COMPOSE down
docker volume rm --force tak-server_db_data
rm -rf tak
rm -rf /tmp/takserver

# Comment me out to save yourself rebuilding........
docker image rm tak-server-db --force
docker image rm tak-server-tak --force
