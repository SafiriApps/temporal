#!/bin/sh
# Runs in the frontend container before the server starts. It brings the PostgreSQL and Elasticsearch
# schemas up to this image's Temporal version, then, once the server is up, makes sure the default
# namespace exists.
#
# Every step is safe to repeat: the schema tools only move forward and do nothing when the schema is
# already current or newer, so this runs on every start, including after a rollback to an older image.
#
# Never add `set -x` here: it would print the database and Elasticsearch passwords into the service logs.
set -eu

lower() {
    printf '%s' "$1" | tr '[:upper:]' '[:lower:]'
}

# === Settings ===

DB=$(lower "${DB:-}")
case "${DB}" in
    postgres | postgresql) DB=postgres12 ;;
esac

SKIP_SCHEMA_SETUP="${SKIP_SCHEMA_SETUP:-false}"
SKIP_DB_CREATE="${SKIP_DB_CREATE:-${SKIP_POSTGRES_DB_CREATION:-false}}"
SKIP_VISIBILITY_DB_SETUP="${SKIP_VISIBILITY_DB_SETUP:-false}"

# PostgreSQL
DBNAME="${DBNAME:-temporal}"
VISIBILITY_DBNAME="${VISIBILITY_DBNAME:-temporal_visibility}"
DB_PORT="${DB_PORT:-5432}"
VISIBILITY_DB_PORT="${VISIBILITY_DB_PORT:-${DB_PORT}}"
POSTGRES_SEEDS="${POSTGRES_SEEDS:-}"
POSTGRES_USER="${POSTGRES_USER:-}"
POSTGRES_PWD="${POSTGRES_PWD:-}"
VISIBILITY_POSTGRES_SEEDS="${VISIBILITY_POSTGRES_SEEDS:-${POSTGRES_SEEDS}}"
VISIBILITY_POSTGRES_USER="${VISIBILITY_POSTGRES_USER:-${POSTGRES_USER}}"
VISIBILITY_POSTGRES_PWD="${VISIBILITY_POSTGRES_PWD:-${POSTGRES_PWD}}"
POSTGRES_PLUGIN="${POSTGRES_PLUGIN:-${DB}}"

# Elasticsearch
ENABLE_ES=$(lower "${ENABLE_ES:-false}")
ES_SCHEME="${ES_SCHEME:-http}"
ES_SEEDS="${ES_SEEDS:-}"
ES_PORT="${ES_PORT:-9200}"
ES_VIS_INDEX="${ES_VIS_INDEX:-temporal_visibility_v1_dev}"
ES_SCHEMA_SETUP_TIMEOUT_IN_SECONDS="${ES_SCHEMA_SETUP_TIMEOUT_IN_SECONDS:-0}"

# Default namespace
SKIP_DEFAULT_NAMESPACE_CREATION="${SKIP_DEFAULT_NAMESPACE_CREATION:-false}"
DEFAULT_NAMESPACE="${DEFAULT_NAMESPACE:-default}"
DEFAULT_NAMESPACE_RETENTION="${DEFAULT_NAMESPACE_RETENTION:-24h}"
SKIP_ADD_CUSTOM_SEARCH_ATTRIBUTES="${SKIP_ADD_CUSTOM_SEARCH_ATTRIBUTES:-false}"

# The `temporal` CLI below talks to the server that is about to start in this container.
if [ -z "${TEMPORAL_ADDRESS:-}" ]; then
    own_host="${BIND_ON_IP:-$(getent hosts "$(hostname)" | awk '{print $1; exit}')}"
    # If this container's address cannot be looked up, go through the service's hostname instead.
    own_host="${own_host:-${RENDER_SERVICE_NAME:-$(hostname)}}"
    case "${own_host}" in
        *:*) TEMPORAL_ADDRESS="[${own_host}]:${FRONTEND_GRPC_PORT:-7233}" ;;
        *) TEMPORAL_ADDRESS="${own_host}:${FRONTEND_GRPC_PORT:-7233}" ;;
    esac
fi
export TEMPORAL_ADDRESS

echo "Temporal auto-setup: preparing schemas for $(temporal-server --version 2>/dev/null || echo 'this Temporal server')."

# === PostgreSQL ===

validate_db_env() {
    case "${DB}" in
        postgres12 | postgres12_pgx) ;;
        *)
            echo "Unsupported DB '${DB}': this image sets up PostgreSQL only (DB=postgres12 or postgres12_pgx)." >&2
            exit 1
            ;;
    esac
    if [ -z "${POSTGRES_SEEDS}" ]; then
        echo "POSTGRES_SEEDS env must be set if DB is ${DB}." >&2
        exit 1
    fi
}

wait_for_postgres() {
    until nc -z "${POSTGRES_SEEDS%%,*}" "${DB_PORT}"; do
        echo 'Waiting for PostgreSQL to start up.'
        sleep 1
    done
    echo 'PostgreSQL started.'
}

# Usage: setup_postgres_database <host> <port> <user> <password> <database> <temporal|visibility>
setup_postgres_database() {
    schema_dir="/etc/temporal/schema/postgresql/v12/$6/versioned"
    if [ ! -d "${schema_dir}" ]; then
        echo "PostgreSQL schema directory not found: ${schema_dir}" >&2
        exit 1
    fi

    # temporal-sql-tool reads the password from the environment, which keeps it off the command line.
    export SQL_PASSWORD="$4"

    # PostgreSQL creates a database named after its user by itself.
    if [ "$5" != "$3" ] && [ "${SKIP_DB_CREATE}" != true ]; then
        temporal-sql-tool --plugin "${POSTGRES_PLUGIN}" --ep "$1" -p "$2" -u "$3" --db "$5" create
    fi
    temporal-sql-tool --plugin "${POSTGRES_PLUGIN}" --ep "$1" -p "$2" -u "$3" --db "$5" setup-schema -v 0.0
    temporal-sql-tool --plugin "${POSTGRES_PLUGIN}" --ep "$1" -p "$2" -u "$3" --db "$5" update-schema -d "${schema_dir}"
}

setup_postgres_schema() {
    echo "Setting up PostgreSQL schema in database ${DBNAME}."
    setup_postgres_database "${POSTGRES_SEEDS}" "${DB_PORT}" "${POSTGRES_USER}" "${POSTGRES_PWD}" "${DBNAME}" temporal

    # With Elasticsearch enabled, visibility data lives there instead of in PostgreSQL.
    if [ "${ENABLE_ES}" != true ] && [ "${SKIP_VISIBILITY_DB_SETUP}" != true ]; then
        echo "Setting up PostgreSQL visibility schema in database ${VISIBILITY_DBNAME}."
        setup_postgres_database "${VISIBILITY_POSTGRES_SEEDS}" "${VISIBILITY_DB_PORT}" "${VISIBILITY_POSTGRES_USER}" "${VISIBILITY_POSTGRES_PWD}" "${VISIBILITY_DBNAME}" visibility
    fi
}

# === Elasticsearch ===

# Waits until Elasticsearch answers. Waits forever unless ES_SCHEMA_SETUP_TIMEOUT_IN_SECONDS is set;
# then it gives up after that many seconds and returns 1.
wait_for_es() {
    wait_started=$(date +%s)
    # No --quiet: that flag makes the tool exit 0 even when Elasticsearch is unreachable.
    until temporal-elasticsearch-tool ping > /dev/null 2>&1; do
        if [ "${ES_SCHEMA_SETUP_TIMEOUT_IN_SECONDS}" -gt 0 ] && [ $(($(date +%s) - wait_started)) -ge "${ES_SCHEMA_SETUP_TIMEOUT_IN_SECONDS}" ]; then
            echo "WARNING: timed out after ${ES_SCHEMA_SETUP_TIMEOUT_IN_SECONDS}s waiting for Elasticsearch at ${ES_SERVER}. Skipping index setup." >&2
            return 1
        fi
        echo 'Waiting for Elasticsearch to start up.'
        sleep 1
    done
    echo 'Elasticsearch started.'
}

setup_es_index() {
    if [ -z "${ES_SEEDS}" ]; then
        echo "ES_SEEDS env must be set if ENABLE_ES is ${ENABLE_ES}." >&2
        exit 1
    fi

    # temporal-elasticsearch-tool reads ES_SERVER, ES_USER and ES_PWD from the environment.
    export ES_SERVER="${ES_SCHEME}://${ES_SEEDS%%,*}:${ES_PORT}"
    # After a timeout the server still starts; the index is set up on the next start.
    wait_for_es || return 0

    echo "Setting up Elasticsearch visibility index ${ES_VIS_INDEX}."
    # Cluster settings and the index template that new indexes are created from.
    temporal-elasticsearch-tool setup-schema
    # Does nothing if the index already exists.
    temporal-elasticsearch-tool create-index --index "${ES_VIS_INDEX}"
    # Adds the fields this Temporal version expects to an existing index. Fields are only ever added.
    temporal-elasticsearch-tool update-schema --index "${ES_VIS_INDEX}"
}

# === Default namespace ===

register_default_namespace() {
    echo "Registering default namespace: ${DEFAULT_NAMESPACE}."
    if ! temporal operator namespace describe --namespace "${DEFAULT_NAMESPACE}" > /dev/null 2>&1; then
        echo "Default namespace ${DEFAULT_NAMESPACE} not found. Creating..."
        temporal operator namespace create --retention "${DEFAULT_NAMESPACE_RETENTION}" --description "Default namespace for Temporal Server." --namespace "${DEFAULT_NAMESPACE}"
        echo "Default namespace ${DEFAULT_NAMESPACE} registration complete."
    else
        echo "Default namespace ${DEFAULT_NAMESPACE} already registered."
    fi
}

add_custom_search_attributes() {
    until temporal operator search-attribute list --namespace "${DEFAULT_NAMESPACE}" > /dev/null 2>&1; do
        echo "Waiting for namespace cache to refresh..."
        sleep 1
    done
    echo "Namespace cache refreshed."

    echo "Adding Custom*Field search attributes."
    temporal operator search-attribute create --namespace "${DEFAULT_NAMESPACE}" \
        --name CustomKeywordField --type Keyword \
        --name CustomStringField --type Text \
        --name CustomTextField --type Text \
        --name CustomIntField --type Int \
        --name CustomDatetimeField --type Datetime \
        --name CustomDoubleField --type Double \
        --name CustomBoolField --type Bool
}

setup_server() {
    echo "Temporal address: ${TEMPORAL_ADDRESS}."

    until temporal operator cluster health 2> /dev/null | grep -q SERVING; do
        echo "Waiting for Temporal server to start..."
        sleep 1
    done
    echo "Temporal server started."

    if [ "${SKIP_DEFAULT_NAMESPACE_CREATION}" != true ]; then
        register_default_namespace
    fi

    if [ "${SKIP_ADD_CUSTOM_SEARCH_ATTRIBUTES}" != true ]; then
        add_custom_search_attributes
    fi
}

# === Main ===

if [ "${SKIP_SCHEMA_SETUP}" != true ]; then
    validate_db_env
    wait_for_postgres
    setup_postgres_schema
fi

if [ "${ENABLE_ES}" = true ]; then
    setup_es_index
fi

# The server starts after this script returns, so this part waits for it in the background.
setup_server &
