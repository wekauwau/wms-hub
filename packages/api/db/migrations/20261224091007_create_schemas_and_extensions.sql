-- squawk-ignore-file ban-drop-extension,ban-drop-schema

-- migrate:up
SET lock_timeout = '1s';
SET statement_timeout = '5s';

CREATE SCHEMA IF NOT EXISTS public AUTHORIZATION wms_owner;
CREATE SCHEMA IF NOT EXISTS ledger AUTHORIZATION wms_owner;
CREATE SCHEMA IF NOT EXISTS audit AUTHORIZATION wms_owner;

CREATE EXTENSION IF NOT EXISTS ltree WITH SCHEMA public;

-- migrate:down
DROP EXTENSION IF EXISTS ltree;
DROP SCHEMA IF EXISTS audit;
DROP SCHEMA IF EXISTS ledger;
