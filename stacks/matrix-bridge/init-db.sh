#!/usr/bin/env bash
# Sourced once by the postgres image when its data volume is empty.
set -e
psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname "$POSTGRES_DB" \
    -v synapse="$SYNAPSE_PASSWORD" -v whatsapp="$WHATSAPP_PASSWORD" \
    -v messenger="$MESSENGER_PASSWORD" -v instagram="$INSTAGRAM_PASSWORD" <<'SQL'
CREATE ROLE synapse LOGIN PASSWORD :'synapse';
CREATE ROLE mautrix_whatsapp LOGIN PASSWORD :'whatsapp';
CREATE ROLE mautrix_meta_messenger LOGIN PASSWORD :'messenger';
CREATE ROLE mautrix_meta_instagram LOGIN PASSWORD :'instagram';
CREATE DATABASE synapse OWNER synapse TEMPLATE template0 ENCODING 'UTF8' LC_COLLATE 'C' LC_CTYPE 'C';
CREATE DATABASE mautrix_whatsapp OWNER mautrix_whatsapp;
CREATE DATABASE mautrix_meta_messenger OWNER mautrix_meta_messenger;
CREATE DATABASE mautrix_meta_instagram OWNER mautrix_meta_instagram;
REVOKE CONNECT ON DATABASE postgres, template1, synapse, mautrix_whatsapp, mautrix_meta_messenger, mautrix_meta_instagram FROM PUBLIC;
SQL
