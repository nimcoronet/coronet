# Logs

Source: `ui/src/pages/logs/LogsPage.jsx`, `ui/src/pages/logs/LogsChart.jsx`, `ui/src/pages/logs/LogsTable.jsx`, `ui/src/pages/logs/LogDetailModal.jsx`, `ui/src/pages/logs/logUtils.js`

The Logs screen (`#/logs`) displays request and application logs stored in `auxiliary.db` (`_logs`). It has a search/filter bar, an activity bar chart driven by the logs stats endpoint, a paginated table, and a detail modal. It is superuser-only through `AppLayout`. There is no "clear logs" control in this UI, although the API supports `DELETE /api/logs`.

## URL state and filters

`LogsPage` keeps filter state in the hash query:

| Parameter | Meaning |
|---|---|
| `filter` | Search/filter input value |
| `logId` | Log id whose detail modal is open |
| `superuserRequests` | `1` when "Include requests by superusers" is enabled (omitted otherwise) |

The include-superusers toggle initial state is true when `superuserRequests > 0` in the URL or `localStorage.pbLogSuperuserRequests` is `1`. Every change writes `pbLogSuperuserRequests` (`1`/`0`) and updates the URL parameter with history replace.

Other filter controls:

- **Searchbar** (`#logs-filter`, placeholder ``Search term or filter like `level > 0` ``): submit updates `filter`.
- **Level select** (`#logs-level-filter`): All levels (`""`), Debug (`-4`), Info (`0`), Warn (`4`), Error (`8`).
- **Toggle** (`#logs_include_superusers`): "Include requests by superusers".
- **Refresh** button: increments a refresh key and reloads chart and table; disabled while list or stats are loading.

Filter construction (`buildLogFilter({filter, includeSuperusers, level})`):

1. When superuser requests are not included: `data.auth!='_superusers'`.
2. When a level is selected: `level = <number>`.
3. Search text normalization:
   - Trim; empty adds nothing.
   - If the text contains any of `=`, `~`, `>`, or `<`, it is treated as a raw filter expression and used unchanged.
   - Otherwise, unless the term is numeric or exactly `true`/`false`, one leading or trailing quote character (`"`, `'`, or backtick) is stripped from the string.
   - The normalized term is expanded through `pb.filter` into `level?~{:searchTerm}||message?~{:searchTerm}||data?~{:searchTerm}`.
4. Every present part is wrapped in parentheses and joined with ` && `.

The resulting filter string is passed to both the logs list and logs stats endpoints.

## Logs activity chart

`LogsChart` is an SVG bar chart of `pb.logs.getStats({ filter, requestKey: null })` results. The card header shows "Logs activity" and either a spinner or `<total> total`, where total is the sum of `total` across all stat buckets.

- Stats entries have `{date, total}` where `date` is a UTC hour bucket string from the server (`YYYY-MM-DD HH:00:00`). Entries with unparseable dates are skipped; valid points are sorted by time.
- Before plotting, the series inserts one zero-count point one hour after the previous point whenever there is a gap greater than 3600 seconds, and always appends a trailing zero-count point one hour after the last bucket.
- Y axis has 5 ticks at `0, step, 2*step, 3*step, 4*step` where `step = max(1, ceil(maxTotal / 4))`. Grid lines are dashed except the baseline.
- Bars use Bootstrap primary colors, rounded corners when wider than 4px, and hover highlight. Hover targets cover each slot; hovering shows a tooltip with `<n> request(s)` and a local-time bucket label formatted `Mon DD, HH:MM` (minutes are shown because UTC hour buckets can start at `:30`/`:45` in non-whole-hour time zones).
- X-axis labels are evenly sampled to fit the width (`floor(innerWidth / 96)` labels, at least 2 when series exists) and formatted `MM/DD HH:MM` (or `MM/DD HHh` on the hour).
- No data and not loading shows "No log statistics found." A small spinner overlays the chart while reloading an existing series. Previous responses are ignored via request sequence counters.

## Logs table

Loads pages of **50** entries with `pb.logs.getList(page, 50, { filter, sort, skipTotal: 1, requestKey: null })` using the active filter and sort state. Default sort is `-@rowid`. Filter/sort/refresh changes reset to page 1 and clear the list; **Load older logs** (only when the last page had 50 entries) loads the next page and deduplicates by id. Old responses are ignored. Errors use `handleApiError` and clear the list when loading page 1. Footer shows `Total: <sum of stats totals>` (or `...` before stats load) and `Loaded: <count>`.

Table (sticky header inside a 65vh scroll area) columns:

- **Level**: colored badge with label and numeric level: `-4` DEBUG (secondary), `0` INFO (success), `4` WARN (warning), `8` ERROR (danger), unknown values `UNKN` (dark).
- **Message**: log message truncated at 1000 characters with `...`, followed by highlight badges.
- **Created**: sortable `SortHeader` for field `created` using the shared toggle (first click selects `-created` descending, next switches to `created` ascending), rendered as local `FormattedDate`.

Rows are focusable (`tabIndex=0`); click, Enter or Space opens the log detail by setting `logId` in the URL.

Highlight badges (`getLogHighlights`):

- If `data.type === 'request'`: in order, `method`, `url`, `status`, `execTime`, `auth`, `authId`, `userIP`, then `referer` (only when it does not include the current browser host), then `error`, `details`. Missing/empty values are skipped. Values are displayed as text, with `execTime` formatted as `<rounded to 2 decimals>ms`, truncated at 80 characters for badges; tooltips show the key and up to 1000 characters.
- Other log types: the first 6 keys of `data` excluding `error`, `details` and `__pb_truncated__`, then `error` and `details` if present.
- Badge classes: `error` danger, `details` warning, `status` danger for ≥500, warning for ≥400, info for ≥300, success otherwise; `method` primary; other keys neutral bordered badge.

Empty state shows "No logs found." with message "No log entries match the current filters." and a **Clear filters** button (clears URL `filter` and level) when a filter or level is active. While loading with no logs, a "Loading logs..." loader row is shown. When records exist, the footer under the table shows either **Load older logs** / "Loading..." or "No more logs to load."

## Log detail modal

`LogDetailModal` is controlled by the `logId` URL param. When `logId` is present (even before the entry loads) it shows a large scrollable modal titled "Log details". It fetches `pb.logs.getOne(logId, { requestKey: null })`:

- Loading: "Loading log details..." loader.
- Failure: error toast via `handleApiError` and closes modal; if `logId` was cleared, renders "Log not found." state. Clearing `logId` also shows the not-found state because the modal is only open when `logId` is truthy.
- Loaded content:
  - **Copy JSON** button copies pretty JSON and toasts "Log copied to clipboard!" (or error toast).
  - Definition list: `id`, `level` badge, `created` (`FormattedDate` local with UTC tooltip), `message` (truncated at 1000), then each `data.*` key in priority order: `execTime`, `type`, `auth`, `authId`, `status`, `method`, `url`, `referer`, `remoteIP`, `userIP`, `userAgent`, `error`, `details`, then any remaining keys in object order. Values are rendered as `N/A` for null/undefined/empty, pretty JSON in a bordered `<pre>` for objects, `execTime` formatted in ms, error text in danger color, details in warning color, other text in monospace with up to 1000 chars.
  - **data (pretty JSON)** section with a `CodeBlock` of `log.data || {}`.
- Footer: **Close** and **Download JSON** (only when loaded) which downloads the pretty-printed log as `log_<timestamp>.json` where the timestamp is derived from `log.created` by replacing the space with `T` and removing `-`, `:`, `.`, and spaces (fallback log id).

## See also

- [Overview](overview.md)
- [Settings pages](settings.md)
- [Logs](../concepts/logs.md)
- [Logs API](../api/logs.md)
- [Request pipeline](../internals/request-pipeline.md)
