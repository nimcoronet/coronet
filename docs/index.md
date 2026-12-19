---
template: home.html
hide:
  - navigation
  - toc
---

## Explore the documentation

- **User guide:** [Coronet wiki](wiki/Home.md) — the full guide, organized into the sections below.
- **Getting started:** [Quickstart](wiki/getting-started/quickstart.md), [installation](wiki/getting-started/installation.md), [command line](wiki/getting-started/cli.md), [configuration](wiki/getting-started/configuration.md), [deployment](wiki/getting-started/deployment.md), [JS/TS SDK](https://nimcoronet.github.io/js-sdk/), [Kotlin SDK](https://nimcoronet.github.io/kotlin-sdk/), [PHP SDK](https://nimcoronet.github.io/php-sdk/), [calling from Kotlin without an SDK](wiki/getting-started/kotlin-client.md), [Dart and Flutter](wiki/getting-started/dart-flutter.md).
- **Concepts:** [collections](wiki/concepts/collections.md), [fields](wiki/concepts/fields.md), [records](wiki/concepts/records.md), [API rules](wiki/concepts/api-rules.md), [filter syntax](wiki/concepts/filter-syntax.md), [authentication](wiki/concepts/authentication.md), [anonymous auth](wiki/concepts/anonymous-auth.md), [files](wiki/concepts/files-and-thumbnails.md), [realtime](wiki/concepts/realtime.md), [settings](wiki/concepts/settings.md), [email](wiki/concepts/email.md), [S3 storage](wiki/concepts/s3-storage.md), [backups](wiki/concepts/backups.md), [logs](wiki/concepts/logs.md), [cron jobs](wiki/concepts/crons.md), [multi-tenancy](wiki/concepts/multi-tenancy.md).
- **Web API:** [overview](wiki/api/overview.md), [records](wiki/api/records.md), [record auth](wiki/api/auth.md), [collections](wiki/api/collections.md), [files](wiki/api/files.md), [realtime](wiki/api/realtime.md), [batch](wiki/api/batch.md), [settings](wiki/api/settings.md), [logs](wiki/api/logs.md), [backups](wiki/api/backups.md), [crons](wiki/api/crons.md), [health](wiki/api/health.md), [SQL console](wiki/api/sql.md).
- **Admin dashboard:** [overview](wiki/admin-ui/overview.md), [collections](wiki/admin-ui/collections.md), [records](wiki/admin-ui/records.md), [settings](wiki/admin-ui/settings.md), [logs](wiki/admin-ui/logs.md), [development](wiki/admin-ui/development.md).
- **Nim library:** [embedding](wiki/library/embedding.md), [app lifecycle](wiki/library/app-lifecycle.md), [hooks](wiki/library/hooks.md), [routing](wiki/library/routing.md), [records](wiki/library/records.md), [collections](wiki/library/collections.md), [migrations](wiki/library/migrations.md), [DSL](wiki/library/dsl.md), [mailer](wiki/library/mailer.md), [filesystem](wiki/library/filesystem.md), [tools](wiki/library/tools.md).
- **Internals:** [architecture](wiki/internals/architecture.md), [database](wiki/internals/database.md), [request pipeline](wiki/internals/request-pipeline.md), [hooks](wiki/internals/hook-system.md), [testing](wiki/internals/testing.md), [PocketBase compatibility](wiki/internals/compatibility.md), [documentation site](wiki/internals/docs-site.md), [contributing](wiki/contributing.md).
- **Design & specs:** [architecture](ARCHITECTURE.md), [API spec](API-SPEC.md), [core spec](CORE-SPEC.md), [DSL spec](DSL-SPEC.md), [S3 spec](S3-SPEC.md), [UI spec](UI-SPEC.md), [decisions](DECISIONS.md), [feasibility audit](feasibility-audit.md).
- **PocketBase reference:** [records API](pocketbase-ref/01-records-api.md), [auth](pocketbase-ref/02-auth.md), [collections & fields](pocketbase-ref/03-collections-fields.md), [filter & search](pocketbase-ref/04-filter-search.md), [other APIs](pocketbase-ref/05-other-apis.md), [core app & CLI](pocketbase-ref/06-core-app-hooks-cli.md), [admin UI](pocketbase-ref/07-admin-ui.md).

Source code and issues: <https://github.com/nimcoronet/coronet> · Releases: <https://github.com/nimcoronet/coronet/releases>.

## Documentation for LLMs (`/llm.txt`)

Every server serves the complete documentation (the wiki plus the specs) as one nested Markdown
document at `/llm.txt` (also `/llms.txt` and `/llms-full.txt`), so coding agents can learn the
API from the running instance. It is built into the binary at compile time and contains no app
data. Turn it off or on at runtime in the admin UI under Settings > Application > "LLM
documentation" (the `llms.enabled` setting, on by default); when off, the paths answer 404.
Build with `-d:coronetNoDocs` to leave the docs out of the binary entirely.

## Known limitations

S3 storage is tested against a fake S3 server in CI and passed once against a real Cloudflare R2 bucket; JavaScript hooks (`pb_hooks`) are an opt-in subset of PocketBase's API (see [JavaScript hooks (pb_hooks)](wiki/library/js-hooks.md)). See [DECISIONS.md](DECISIONS.md) and [Compatibility with PocketBase](wiki/internals/compatibility.md) for every known gap and divergence.

## License

MIT, see [LICENSE](https://github.com/nimcoronet/coronet/blob/main/LICENSE). The vendored SQLite
amalgamation is public domain; the vendored stb libraries are public domain or MIT (dual licensed,
see the end of each header in `src/coronet/vendor/stb/`).
