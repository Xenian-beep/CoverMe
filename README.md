# CoverMe

A personal Flutter app for tracking manga, manhwa and manhua across several source
sites. It keeps your library, tells you when a followed series gets a new chapter,
and has a Discover tab that merges every source into one searchable, filterable
catalogue.

Built for personal use. Android is the main target. The app also builds for iOS, but
background work (update checks and catalogue lookups) is Android-only.

## Features

- **Home** – opens on shelves built around reading: **Continue reading** (the series
  you read last first, with a progress bar and a "+3" badge for chapters you're behind),
  **New chapters** and **Favourites**. Below them is the library as a list or grid. The
  top bar slides away while scrolling, and when nothing is new a short "all caught up"
  note replaces the New chapters shelf.
- **Library** – add series from Discover or by hand, with a category, favourite and
  follow flags (follow means new-chapter alerts), last read and last known chapter,
  "NEW" badges, and sorting. Long-press any series for quick actions: open, mark the
  latest chapter as read, favourite, follow.
- **Favourites** tab for quick access.
- **Series detail** – chapters merged from every source of a series, grouped by chapter
  number, with a source/language choice for each. Open a chapter on its original site,
  mark it as read, or edit the latest chapter yourself. Opening a chapter counts as
  reading and puts the series first on Continue reading.
- **Update checks** – refreshes when the app opens, resumes or is pulled to refresh. On
  Android a WorkManager task also checks followed and favourite series about once an
  hour and posts a notification for new chapters, with its own record so the same
  chapter isn't announced twice.
- **Discover** – one catalogue built from every source in the gist:
  - duplicates and alternate names are merged into a single entry that lists all its
    sources
  - search matches any alternate title
  - filters: genres (include or exclude), type, status, minimum star rating, sort order
    (including top rated), and an option to include series whose details aren't known yet
  - star ratings, averaged across every site that rates the series
  - results come in pages of 20 with a page bar
  - always opens on page 1 of the latest releases, with no search or filters carried over
    from last time. It shows what is already stored, and once the newest pages of every
    site have been read, page 1 is rebuilt from them (if you haven't touched anything yet)
  - page 1 is every site's newest releases taken in turns, so no single source fills it;
    deeper pages follow each site's list further back
  - pages never change while you browse. New releases are fetched in the background and
    "New updates · tap to refresh" appears; the list only re-sorts when you refresh.
    Reaching the last page adds the older series found since, at the end
  - the catalogue keeps growing in the background, newest pages first and then older ones
  - Read, jump-to-chapter and add-to-library work from each card
- **Rules live in a GitHub Gist**, so a broken selector can be fixed without releasing
  a new build.
- Light and dark themes.

## Tech stack

- **Flutter / Dart** – Material 3, `google_fonts`, `cached_network_image`
- **Hive** – local storage for the library, cached rules and the catalogue
- **http + html** – requests and CSS-selector scraping
- **WorkManager + flutter_local_notifications** – background checks and alerts (Android)
- **Data sources** – MangaDex API, AniList GraphQL, source site pages
- **GitHub Gist** – remote scraper rules and genre aliases
- **Tooling** – `build_runner`, `hive_generator`, `flutter_launcher_icons`

## How it works

```
lib/
  main.dart                 startup, Hive boxes, WorkManager registration
  background_tasks.dart     headless isolate entry point: update checks and catalogue work
  models/                   Series (Hive), ScrapedManga, DiscoverQuery, Chapter
  services/
    scraper_config_service  downloads + caches the scraper rules gist
    scraper_service         latest chapter, first chapter, site rules
    mangadex_service        MangaDex API
    series_detail_service   chapter lists from every source
    series_matcher          title/alt-name/cover matching
    update_checker_service  foreground + background new-chapter checks
    notification_service    local notifications
    library_service         add to / link into the library
  catalog/                  the Discover catalogue (see below)
  screens/ widgets/ theme/  UI
```

### The catalogue

Discover doesn't query each site live. It reads a local catalogue that is filled in
three steps:

1. **Sync** (`catalog_sync`, `site_crawler`) – reads each source's browse pages: the
   newest pages every time, plus deeper pages on each run.
2. **Enrich** (`catalog_enricher`, `meta_providers`) – gives every entry the app's own
   genres, status and type, trying MangaDex, then AniList, then the site's own series
   page. New alternate names found along the way are used to merge duplicates. When
   MangaDex has no match and details are still missing, the other sites are searched by
   title first (`source_finder`, through each site's `searchUrlTemplate`); a source found
   that way is added to the entry and its series page is read like any other.
3. **Query** (`catalog_store`) – search, filters, sorting and paging all run on the
   local catalogue, so every source is filtered the same way.

While the app is open, `catalog_grower` keeps this going on its own. The moment the app
starts, every 10 minutes, and when it comes back to the foreground, it re-reads the newest
pages of every site. Each series gets its position in its site's latest-updates list, and
series that fell out of the newest block move down. In between it crawls one deeper page per
site at a time, looking up details for the series on screen before the rest, reading release
times, and re-checking other sites for new sources. It pauses when the app goes to the
background. A site whose listing isn't latest-first can opt out with
`"latestOrdered": false` in its `browse` block, so its order doesn't land at the top.

**The combined latest feed.** Discover's default order takes each site's own newest-first
list in turns: every site's newest series, then every site's second, and so on. Inside one
site the order is its list position, or the newest release time for a site that gives times
but no order. A series on several sites sits where it ranks best. Series no site has placed
yet come last.

**Release times.** Where a site gives one it is used: Asura and MangaDex supply exact
timestamps in their data and Vortex puts a `<time>` in each card (it is the newest chapter
that has a time, so it can be slightly old). Lagoon and Mgeko only show a time on the series
page, so the app opens a few of those pages per round for series near the top of their list
(`series.latestTimeSelector`). This runs in the background crawl, never on the way to
showing page 1.

**While the app is closed.** The hourly background task does catalogue work in two parts,
both through small files next to the Hive boxes, because the task never opens the
catalogue's own boxes:

- `catalog_inbox` – it fetches the newest pages of every site and leaves them in a file.
- `enrich_handoff` – when the app goes to the background it writes `enrich_queue.json`, the
  series still waiting for details (the ones on screen first). After the chapter check, the
  task looks a few at a time up with the same code the app uses (`CatalogEnricher.lookup`),
  within a time budget of about seven minutes, and writes `enrich_results.json`. Anything it
  didn't reach stays queued for the next run.

The app merges both files, duplicates included, when it starts or comes back to the
foreground.

Each series also remembers when other sites were last searched for it. After 4 days (then
5, 6 and up to 7 while nothing new turns up) the grower searches the sites that don't carry
it yet and adds any new source it finds. Existing sources are never removed.

Genres from every site are mapped onto one vocabulary (`taxonomy`). Unrecognised
labels become free-form tags instead of being thrown away. Type and status follow a
precedence order: your own value, then MangaDex, then AniList, then a site page, then
a listing card.

## Sources and the gist

Source sites are described in `scraper_rules.json` in a GitHub Gist. Current sources:

| Site | How it is read |
| --- | --- |
| Asura Scans | data inside an Astro page's island props, chapter links on the series page |
| Lagoon Scans | HTML archive cards, chapter list on the series page |
| Vortex Scans | HTML archive cards, chapter links on the series page |
| Mgeko | JSON endpoint returning card HTML, HTML series pages |
| MangaDex | public API |

Main keys in a site's entry:

| Key | Purpose |
| --- | --- |
| `displayName`, `imageReferer` | label shown in the app, referer for cover images |
| `mode`, `selectors`, `matchText`, `hrefPattern` | how to read the latest chapter: `linkText`, `cssSelector` or `cssHref` |
| `browse` | URL template with `{page}`, plus `mode` (`html`, `jsonHtml`, `astro` or `json`), facet URLs and an optional `searchUrlTemplate` with `{query}` and `{page}` (also used for title search). `astro` and `json` also take `listPath`, `totalPagesPath` and a `fields` map of paths such as `genres.*.name`. `latestOrdered: false` marks a listing that isn't latest-first |
| `listing` | selectors for one card: item, title, cover, chapter link, `chapterHrefPattern` (read the chapter number from the link when the text lacks it), description, `ratingSelector` and `ratingScale`, and `timeSelector` with `timeAttribute` for a release time |
| `series` | selectors for a series page: title, alt titles, genres, status, description, and `latestTimeSelector` for when the newest chapter came out |
| `chapters` | chapter list for the detail screen: a JSON endpoint, or `mode: html` with `itemSelector` and `hrefPattern` |
| `firstChapterSelector` | link that opens chapter 1, used by Read in Discover |

`mode: cssHref` reads the chapter number from a link's `href` with `hrefPattern`. Use
it when the link text carries noise such as "5 hours ago". Add `"pick": "max"` when
the list isn't newest-first: the highest number among all matching links wins.

Ratings: every site's score is put on a 0-10 scale (`ratingScale` says what the site's
best score is, 5 for five-star sites). A series on several sites shows the average of
the sites that rate it.

An optional second gist, `taxonomy.json`, overrides genre aliases and ignored labels
without shipping an update. The app falls back to its built-in aliases if it can't be
loaded.

## Setup

1. Install Flutter (the project targets Dart `^3.13.2`).
2. `flutter pub get`
3. Generate the Hive adapter: `dart run build_runner build --delete-conflicting-outputs`
4. Point the app at your gists: the rules URL in `scraper_config_service.dart` and the
   taxonomy URL in `catalog/taxonomy.dart`. Use the raw URL without a commit hash, so it
   always serves the latest version:
   `https://gist.githubusercontent.com/<user>/<gist-id>/raw/<file>.json`
5. Launcher icons (optional): `dart run flutter_launcher_icons`
6. `flutter run`

The catalogue opens itself the first time Discover or the grower needs it, so `main.dart`
doesn't have to. To use the taxonomy gist, call `unawaited(Taxonomy.loadOverrides());` in
`main.dart` after `ScraperService.initRules()`.

### Notifications on Android

Android 13+ asks for notification permission at first launch. Some phones stop
background work for apps with battery optimisation on, so exempt the app if checks
don't arrive. Android decides exactly when periodic work runs, so expect delays.

## Known limits

- A new catalogue starts without genres, status or type for most scraped titles. They
  fill in as enrichment runs (in the app and, on Android, in the background), so genre
  filters improve over time.
- Titles are matched by exact normalised title or alternate name. Titles that differ
  more than that stay as separate entries, and title search only finds a series on
  another site by the same rule.
- Title search only covers sites whose `browse` block has a `searchUrlTemplate`.
- Selectors are tied to each site's markup. A layout change breaks that site until the
  gist is updated.
- Mgeko's "Jump to chapter" builds a guessed link and may not exist. Open chapters from
  the series detail list instead.
- No background update checks or background catalogue work on iOS.
- The background refresh runs on Android only, about once an hour, and the phone decides
  exactly when.
- No accounts and no sync between devices.

## Roadmap

Nothing queued right now.