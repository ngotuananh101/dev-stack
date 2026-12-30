# Adaptive table pagination

## Intent and scope

Show as many **complete** rows as fit in each desktop table, with page controls instead of vertical scrolling. Apply this to Apps, SQL databases, Redis keys, Sites, Supervisor, Cron and Tunnels. Keep existing filtering, ordering, actions, loading/error handling and empty states. No changes to data fetching, storage, horizontal tab strips, log viewers or editors.

## Approaches

1. **Shared table frame (selected).** Each screen passes all filtered items. One presentation widget owns layout, page state and navigation. Planning columns across all matches keeps them aligned between pages.
2. Page-level wrapper. Keeps the existing page/table split but repeats state handling and can shift columns when the widest action group leaves the page.
3. Separate pagination per screen. Allows local variations but duplicates sizing and edge-case handling without a need for different behavior.

## Layout and state

- Add a generic widget under `lib/shared/widgets` taking a header, filtered items, row extent, row builder and optional empty content. Keep the feature-specific column plans, controls and callbacks in each table. Remove the fixed 9/10-row pagination from Apps and Databases.
- Let Flutter lay out the header and border before measuring the remaining space with `LayoutBuilder`. Use the actual table constraints, not window dimensions or guessed toolbar heights. Each table supplies one row extent for both sizing and rendering, including separators and enough room for its tallest state (e.g. Cron's switch and schedule, Tunnels' progress indicator).
- If all rows fit, show them without a pager. Otherwise reserve the gap and `CompactPagination` footer, then divide the remaining height by the row extent and round down (minimum one). Render only that page in a non-scrolling column. Mark the last visible row as last. Keep the pager at the bottom even on a short last page. Example: 15 records at 6 rows per page give ranges 1–6, 7–12 and 13–15.
- Keep the one-based page number on resize and status updates. Clamp to the last valid page when capacity grows or data shrinks; do not restore a stale page if the list grows again. Empty results reset to page 1 without a range or controls. Use stable widget keys to reset on changes to category, search, engine or Redis database, not on list identity changes.
- Sites selection remains page-independent. The header checkbox still selects all filtered sites across pages; the toolbar counts all selected IDs.

## Verification

Test exact-fit boundaries, 15-row navigation, resize, deletion on the last page, empty lists, filter resets and status updates. Exercise all seven tables with populated fixtures, including narrow layouts and Sites selection. Verify whole rows, no vertical table scroll, reachable actions and stable column alignment. Run layout regressions, architecture check, analysis and Flutter tests with offline fakes and in-memory or temporary data only.
