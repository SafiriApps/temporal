# Image for temporal-history, temporal-matching and temporal-worker. The frontend uses auto-setup/Dockerfile.
# It has no `temporal` CLI: run CLI commands from the temporal-frontend shell.
# Keep the version identical in both files, and change it one minor version at a time (see "Upgrading Temporal" in the README).
ARG TEMPORAL_VERSION=1.31.5
FROM temporalio/server:${TEMPORAL_VERSION}

COPY temporal-cluster/server/dynamicconfig.yaml /etc/temporal/dynamicconfig.yaml
COPY temporal-cluster/server/dynamicconfig_es.yaml /etc/temporal/dynamicconfig_es.yaml
COPY temporal-cluster/server/config_template.yaml /etc/temporal/config/config_template.yaml
COPY temporal-cluster/server/start.sh /etc/temporal/start.sh

# Without this the server ignores config_template.yaml and uses the template built into its binary.
ENV TEMPORAL_SERVER_CONFIG_FILE_PATH=/etc/temporal/config/config_template.yaml

ENTRYPOINT ["/bin/sh", "/etc/temporal/start.sh"]
