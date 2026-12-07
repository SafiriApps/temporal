# Image for temporal-frontend: the server plus the schema tools, so it can migrate the databases before it starts.
# Temporal stopped publishing temporalio/auto-setup after 1.29; this rebuilds it from the two images that replace it.
# Keep the version identical to ../Dockerfile, and change it one minor version at a time (see "Upgrading Temporal" in the README).
ARG TEMPORAL_VERSION=1.30.9
FROM temporalio/admin-tools:${TEMPORAL_VERSION} AS admin-tools
FROM temporalio/server:${TEMPORAL_VERSION}

# The schema tools and schema files must come from the same release as the server.
COPY --from=admin-tools /usr/local/bin/temporal /usr/local/bin/temporal-sql-tool /usr/local/bin/temporal-elasticsearch-tool /usr/local/bin/
COPY --from=admin-tools /etc/temporal/schema /etc/temporal/schema

COPY temporal-cluster/server/dynamicconfig.yaml /etc/temporal/dynamicconfig.yaml
COPY temporal-cluster/server/dynamicconfig_es.yaml /etc/temporal/dynamicconfig_es.yaml
COPY temporal-cluster/server/config_template.yaml /etc/temporal/config/config_template.yaml
COPY temporal-cluster/server/start.sh /etc/temporal/start.sh
COPY temporal-cluster/server/auto-setup/auto-setup.sh /etc/temporal/auto-setup.sh

# Points the `temporal` CLI at this cluster in Render's Shell tab and over SSH (login shells read .profile, others read $ENV).
COPY temporal-cluster/server/auto-setup/profile /home/temporal/.profile
ENV ENV=/home/temporal/.profile

# Without this the server ignores config_template.yaml and uses the template built into its binary.
ENV TEMPORAL_SERVER_CONFIG_FILE_PATH=/etc/temporal/config/config_template.yaml

ENTRYPOINT ["/bin/sh", "/etc/temporal/start.sh"]
