# Coronet wiki

Coronet is a single-binary backend written in Nim, compatible with PocketBase's REST and realtime
API. It runs as a standalone server and can also be embedded as a Nim library. This wiki
documents all of it. Every page states the source files it describes.

## 1. Getting started
- [Installation and building](getting-started/installation.md)
- [Quickstart](getting-started/quickstart.md)
- [Command line](getting-started/cli.md)
- [Configuration and the data directory](getting-started/configuration.md)
- [Deployment](getting-started/deployment.md)

## 2. Concepts
- [Collections](concepts/collections.md)
- [Fields (all 14 types)](concepts/fields.md)
- [Records](concepts/records.md)
- [API rules](concepts/api-rules.md)
- [Filter syntax](concepts/filter-syntax.md)
- [Authentication](concepts/authentication.md)
- [Anonymous auth (Coronet extension)](concepts/anonymous-auth.md)
- [Files and thumbnails](concepts/files-and-thumbnails.md)
- [Realtime](concepts/realtime.md)
- [Settings](concepts/settings.md)
- [Email](concepts/email.md)
- [S3 storage](concepts/s3-storage.md)
- [Backups](concepts/backups.md)
- [Logs](concepts/logs.md)
- [Cron jobs](concepts/crons.md)
- [Multi-tenancy (Coronet extension)](concepts/multi-tenancy.md)

## 3. HTTP API reference
- [Overview: errors, pagination, fields, expand, rate limits](api/overview.md)
- [Records](api/records.md)
- [Record auth](api/auth.md)
- [Anonymous auth (Coronet extension)](concepts/anonymous-auth.md)
- [Collections](api/collections.md)
- [Files](api/files.md)
- [Realtime](api/realtime.md)
- [Batch](api/batch.md)
- [Settings](api/settings.md)
- [Logs](api/logs.md)
- [Backups](api/backups.md)
- [Crons](api/crons.md)
- [Health](api/health.md)
- [SQL console](api/sql.md)

## 4. Admin dashboard
- [Overview](admin-ui/overview.md)
- [Collections and the collection editor](admin-ui/collections.md)
- [Records](admin-ui/records.md)
- [Settings pages](admin-ui/settings.md)
- [Logs](admin-ui/logs.md)
- [Developing the dashboard](admin-ui/development.md)

## 5. Using Coronet as a Nim library
- [Embedding Coronet](library/embedding.md)
- [App lifecycle](library/app-lifecycle.md)
- [Hooks reference](library/hooks.md)
- [JavaScript hooks (pb_hooks)](library/js-hooks.md)
- [Routing and middlewares](library/routing.md)
- [Working with records](library/records.md)
- [Working with collections](library/collections.md)
- [Migrations](library/migrations.md)
- [Typed collections (DSL)](library/dsl.md)
- [Mailer](library/mailer.md)
- [Filesystem](library/filesystem.md)
- [Tools (security, cron, datetime, ...)](library/tools.md)

## 6. Internals
- [Architecture](internals/architecture.md)
- [Database layer](internals/database.md)
- [Request pipeline](internals/request-pipeline.md)
- [Hook system](internals/hook-system.md)
- [Testing (unit + JS SDK comparison)](internals/testing.md)
- [Compatibility with PocketBase](internals/compatibility.md)

## 7. [Contributing](contributing.md)
