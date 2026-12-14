# What Mellow changed in WebLibre

This is the "prominent notice" the AGPL (§5a) asks a modified version to carry, and a map for
anyone — including future me — trying to work out why this tree no longer looks like its upstream.

**Forked from** WebLibre `v0.30.0-alpha-11` (commit `045de46b`, 2026-09-10).
**Modified from** 2026-09-11 onwards, on branch `zen-model`.
**Scale** as of 2026-09-15: 451 commits, 1,402 files touched, +110,712 / −873,311 lines. Most of
that deletion is data, not code: ~654k lines were the Tor package's bundled GeoIP tables. The code
itself lost ~168k lines in the app and ~37k in the plugin layer.

Two goals decided every one of those commits: **parity with Zen Browser's spaces sync**, and
**keeping WebExtension support working**. Anything that served neither was a candidate for
deletion.

---

## 1. Added: a Zen Browser sync client

The reason this fork exists.

- A **Sync 1.5 client for Zen's `spaces` collection** (engine version 3), speaking the record
  format Zen's own sync engine writes: spaces with their order, icon, theme and container binding,
  plus the pinned-tab essentials. It round-trips — desktop edits land on the phone and phone edits
  land on the desktop.
- **Local-only state never leaves the device.** The projection layer separates what Zen owns from
  what this client keeps for itself (last-used tab per space, rail side, accent), because uploading
  a local field is how you corrupt somebody else's browser.
- **Tombstone canaries.** Upstream Zen has a bug where a sync round can delete spaces. The
  uploader refuses to write a payload that would tombstone records it did not mean to, and a test
  suite (`spaces_sync_canary_test.dart`) pins the shapes that must never be sent.
- Firefox Sync's own engines — history, bookmarks, tabs — still run, over the same account.

## 2. Reshaped: the data model and the chrome

WebLibre organises browsing into containers and isolated tabs. Mellow organises it the way Zen
does, and rebuilt the browser chrome around it.

- **Spaces, nested folders, essentials.** Tabs live in a space; folders nest arbitrarily deep;
  pinned tabs are per-space essentials. Every space remembers the tab it was last on, so switching
  back lands where you left rather than on a new-tab page.
- **A wide vertical rail** on unfolded and tablet-sized screens (Zen-shaped: flat glyphs, the
  active space taking the accent), a **compact bar** on phones, and an optional **slide-out rail**
  that an Android predictive-back swipe from either edge drags in — with the other edge still
  going back, and the panel staying open while you hunt through tabs.
- **One toolbar.** The contextual button strip was removed as a place; the configured button set is
  drawn by the toolbar row itself, above the address bar, and can be hidden entirely (the way back
  in is a long-press on the space switcher).
- **Handedness** throughout: which side the space switcher sits on, which edge the rail docks to,
  and a swipe that moves it.
- **A spotlight-shaped URL popup**: field first, suggestions and history as you type, no
  recent-searches dead space.

## 3. Reshaped: settings, theme, search

- **Settings were reorganised** from upstream's list into eight categories behind one search box
  (Appearance & Layout, Tabs & Spaces, Links & Sites, Search, Privacy & Security, Extensions,
  Firefox Sync, Advanced), two-pane on wide screens. Dozens of options were deleted in favour of
  fixed defaults; every retired section title survives as a search keyword.
- **The fork owns its own settings model** (`ZenSettings`, a separate partition of the settings
  table) rather than extending upstream's, so the two can diverge without fighting.
- **A new theme.** Neutral black/white/grey surfaces built by hand instead of Material 3's seeded
  tint, hairline borders instead of grey section fills, and a single user-chosen accent driving
  every highlight, toggle and selection. Android dynamic colour now only supplies that accent.
- **Search was rebuilt**: upstream's "bangs" database and hosted search were replaced by a provider
  model with custom engines. Defaults are Brave for search and suggestions.
- **Profile defaults**: a service seeds uBlock's optimised lists and 177 privacy preferences once
  per profile. The aggressive ones (RFP, WebGL and JIT disabling, local-network blocking) are left
  opt-in because they break sites.

## 4. Removed

Twelve phases of deletion. By area:

| Area | Gone |
| --- | --- |
| Hosted service tier | Accounts, search credits, web search, PrivacyPass — which took the whole Rust build step with it |
| Network | Tor integration and the multi-protocol proxy client (with their GeoIP data) |
| Tabs | Isolated tabs, child/parent tab trees, tab-direction settings |
| Home | Quotes, popular sites, history highlights, wallpapers, the onboarding wizard |
| Content | Feeds, small web, bangs, reader *view*, top sites, open-link tools |
| AI | The ML engine extension, on-device models, translation |
| Other | Web push (UnifiedPush was its only transport), the quick-switcher buttons, the home search bar option |

Readability *extraction* stayed — it feeds local full-text search. Containers, bookmarks, history,
find-in-page, context menus, app links and the intent gatekeeper all stayed.

## 5. Added: developer affordances

- A **remote debugging** toggle (`adb forward tcp:6000 localabstract:<app-id>/firefox-debugger-socket`
  → `about:debugging`).
- **Eruda** as an on-device element inspector, in the page menu.

## 6. Schema migrations

Forks that change the data model owe migrations, not fresh installs:

- tabs `v20 → v21` — drop `parent_id` with the tab tree.
- user `v11 → v12` — search history.
- user `v12 → v13` — the fork's own settings partition.
- user `v13 → v14` — drop onboarding state.
- user `v14 → v15` — drop the quick-switcher button table.

## 7. How this fork tracks upstream

Measured, not guessed: 78% of upstream's last 200 commits touch a file this fork has modified, and
replaying our patch over a three-month upstream jump produced 114 conflicts against 79 clean files.
So Mellow **tracks upstream selectively**: it takes the plugin layer (GeckoView / Android
Components), dependency and build upkeep, and fixes to files it does not touch — roughly 42% of
upstream's work, and the part that would otherwise have to be maintained here. It leaves upstream's
tab, browser and UI feature work alone, because this fork replaced those semantics and a textually
clean merge can still be wrong.

The identifiers were renamed too, all of them: the Dart package (`weblibre` → `mellow`), the app
directory (`apps/weblibre` → `apps/mellow`), the Kotlin packages and application id
(`eu.weblibre.*` → `app.mellow.browser.*`), the Android resource prefix (`weblibre_` → `mellow_`).
That is what puts Mellow in its own application-id namespace instead of squatting in upstream's,
at the price of making every upstream patch conflict on contact with an import block.

The price is paid mechanically rather than by hand: `.claude/skills/upstream-sync/identifiers.py`
holds the mapping and doubles as a patch filter, so upstream commits are translated on the way in
(`git format-patch | identifiers.py | git am -3`). It rewrites identifier *tokens* only — licence
headers, upstream URLs, the settings-export format marker and the `weblibre_settings` sync key all
keep the old name, because those either credit upstream or travel off the device.

## 8. Upstream sync, December 2026

WebLibre reviewed to `4305faa7` (23 Nov 2026), Zen `src/zen/sync` to `5375bc1`
(spaces engine still version 3). Taken: Gecko 159.0 with refreshed
fingerprinting targets, profile-safe add-on updates and browser-state
isolation, add-on data-consent changes with engine baseline prefs, the
browser lock cover, the focus-overlay fix, Alt-Svc clearing, hit-result
gaps, component versions in About, Mullvad DNS retirement, MTE, and the PWA
install default. Zen's missing-built-in-container fix needed no code here —
the applier already synthesised `builtin-1..4`; an out-of-order test now
pins it. Deferred with reasons in the PR: hairline/Android 16, remembered
dialog decisions, container inheritance, URL rendering, backup folder
handling. Everything else in the range was skipped by policy (release
housekeeping, translations, auto-updater, onboarding/gating, split view and
other replaced tab/UI semantics, proxy/Tor/push).
