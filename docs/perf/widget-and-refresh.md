# Widget recovery and refresh work

## Blank widgets after an app update

The shared `ReadingSnapshot.json` was valid: 4,991 bytes, 3,258 unread stories,
and six entries in each reading collection. App and extension shared the same
signed App Group. The failure happened when WidgetKit archived the view, not
when Nook loaded RSS data.

The installed app was 0.1.75 (build 79). Its widget process had survived since
November 16. The running arm64 executable UUID was
`F008756A-51B8-3C23-BF56-3101A9945AAD`, while the installed executable UUID was
`02F02239-E052-3C83-B8C7-51EF4AAF3696`. `chronod` repeatedly rejected it with
`WidgetKit.WidgetArchiver.ValidationError.bundleStubNotSupported` and
`Bundle version did not match`. A process sample's bundle version came from the
new on-disk plist, so that version alone could not identify stale running code.

Terminating only that verified Nook extension and registering the installed
extension produced a new process and accepted widget archives. The user
confirmed that the widgets displayed normally. No library, container, system
widget host or LaunchServices database was reset.

The app now reloads timelines once per installed version/build independently of
snapshot equality. The extension checks its **loaded** Mach-O UUID against its
installed architecture slice before producing a placeholder, snapshot or
timeline. It exits only itself if replacement is proven, allowing WidgetKit to
launch current code. Unknown/malformed/unreadable binaries fail open. A signed,
sandboxed probe detected an actual executable replacement (`false` before,
`true` after); process enumeration from that sandbox was unavailable, so the app
does not rely on inspecting or signalling other processes.

This guard must already be present in a running extension to detect its next
replacement. It cannot retrofit code into an extension from an older release;
the already-stuck process in this investigation was recovered separately.

References: Apple's [WidgetCenter](https://developer.apple.com/documentation/widgetkit/widgetcenter)
and [timeline updates](https://developer.apple.com/documentation/widgetkit/keeping-a-widget-up-to-date).

## Background compositing in full-color mode

The update-recovery problem and the dark background are separate. After the
current extension was running, `.ultraThinMaterial` still looked like an opaque
dark plate in Notification Center. A `Color.clear` container produced black;
an isolated SwiftUI material preview did not predict the WidgetKit result.
Home, Reminders and Nook were all logged in `fullColor` with background policy
`Include`, so the comparison did not involve different system appearance modes.

The installed Home extension imports WidgetKit's non-public
`preferredBackgroundStyle` and `WidgetBackgroundStyle.blur`. The macOS 26.5
public Swift interface omits them, and a normal type check rejects the call.
The SDK linker stub exports the symbols. This explains why replacing only the
SwiftUI container's content did not reproduce Home's host background request.

The [independent widget experiment](../../tools/demos/widget-background/README.md)
uses temporary SDK declarations, separate app/extension IDs and preview stories
only. Actual WidgetKit timelines succeeded for all three variants on macOS
26.5.1. The user's comparison over a bright colored background confirmed:

| Variant | Actual appearance in `fullColor` |
| --- | --- |
| Public material | Dark plate |
| Private host blur + clear container | Blurred background color with readable tint |
| Private transparent host + clear container | Much more visible underlying content |

The user selected **host blur (B)** and authorized production deployment. All
four macOS widget kinds now apply that host request with a clear removable
container. `NookWidgetHostBackground` weak-links the function, opaque result
descriptor, blur case and enum metadata accessor, checking every symbol before
forming the private configuration. Its stored type contains only the public
configuration; the guarded computed projection is not inlined into fallback.
If the API is absent, the original material background remains available.

The widget target alone generates a six-file SDK declaration overlay under
DerivedData using a sandboxed build phase with explicit inputs and outputs.
Nothing modifies the installed SDK or embeds Apple's framework in the app.
The iOS targets do not use the bridge. This is still an unsupported API:
present symbols cannot guarantee identical behavior after every OS update.

Validation includes `make build`, a Release widget for both arm64 and x86_64,
and inspection of all four weak imports in each architecture. Running
`python3 tools/check-widget-host-background.py` builds the actual widget source
both normally and with its private function/opaque metadata imports renamed to
nonexistent symbols. Both executables launch and construct all four public
widget configurations; the missing-symbol case reports the fallback available.
This check covers linking and configuration construction, not an OS without
the API rendering a timeline. The installed Release widget also generated
accepted actual-article timelines for Latest and Recommended and placeholders
for every supported widget kind/size on macOS 26.5.1. System appearance and
library data were unchanged.

## Quiet Shelf reading layout

The reading widgets adopt the selected G design from the isolated Glass Lab.
The system frame is the only surrounding Glass plate. Equal-height rows use
amber ordinal markers and fine dividers, with source/date above the headline.
The existing Latest, Recommended and Recently Read kinds remain stable, showing
one, two or four stories in small, medium and large sizes. Reading shortcuts
keep their existing configuration. The host blur bridge and fallback remain
unchanged; the content does not draw an additional material or outer stroke.

Reading configurations disable the system content margins and own their
12–14-point insets. Headers keep the collection name and omit the wordmark if
both cannot fit. Small headlines use three lines; other sizes use two. Medium
rows use 12-point headlines with extra vertical room for long titles. Empty and
unconnected-library messages retain their collection-specific actions.

The bounded App Group snapshot supplies up to two waiting candidates beyond
the visible rows. Waiting and visible stories share one `ForEach` keyed by
article ID, so a candidate moving into view keeps its identity. Waiting rows
hide their text, hit targets and accessibility elements. Known rows retain
their positions unless their collection order changes; new arrivals enter
from the bottom. Transitions use 0.55 seconds and respect Reduce Motion. Each
library has a separate presentation identity, preventing cross-library reuse.

Every production timeline entry is immediately readable. Unlike the motion
demo, the provider does not publish a folded intermediate timeline or start
an unfolding timer: WidgetKit may defer later entries. Data update animations
follow [WidgetKit's supported transitions](https://developer.apple.com/documentation/widgetkit/animating-data-updates-in-widgets-and-live-activities);
their actual playback remains controlled by the host.

Article links keep their library-scoped token and recommendation attribution;
the entire small widget opens its first story, while larger rows have individual
links. Presentation changes do not fetch feeds, run recommendation inference,
change snapshot schemas, or write user library state.

Verification uses the actual production SwiftUI content with a read-only local
snapshot, long Korean/English headlines, empty collections and no library.
Small/medium/large layout captures cover light and dark appearances, with extra
placeholder and accented-branch captures. The small English header initially
truncated the wordmark; adaptive header selection fixes it. Medium two-line
headlines have additional room above the separator. The main build, existing
snapshot/deep-link tests and host API presence/absence construction checks pass.
These renders verify content layout, not Notification Center compositing or
the timing of actual timeline animations. The installed app is not replaced
by the layout harness.

## App language and widget language

The extension has its own defaults and may outlive several app sessions.
Changing the app's `AppleLanguages` override does not change the extension's
cached bundle language. Previously, the snapshot contained no language and the
publisher ignored language preference changes, leaving widgets in the system
language even after Nook relaunched.

Snapshots carry an optional `languageIdentifier` plus `systemLanguages` and
`systemLocaleIdentifier`. The latter two come from `NSGlobalDomain`, not the
app or extension's cached `Locale.preferredLanguages`: a process launched in
English can retain English after the user returns to System Default. Widgets
resolve that choice from the published OS preferences instead. Missing fields
preserve compatibility with older snapshots. Language and regional preferences
are part of snapshot equality. The publisher updates them on startup, app
preference changes and system locale notifications
without waiting for library bootstrap or reranking stories. Every serialized
write stamps the current preference, so a ranking result begun in the previous
language cannot restore that language later.

Widget content resolves catalog strings from the selected `.lproj` bundle and
sets the same locale for dates/numbers. Passing a locale to
`String(localized:locale:)` alone does not override the bundle's selected
localization. Collection headings, empty states, shortcuts, accessibility hints,
gallery descriptions and preview text use the shared selection. Unavailable
translations fall back to English; article titles and source names stay intact.
WidgetKit still schedules the actual timeline reload requested after publication.

Regression checks cover language-only writes, unchanged-story preservation,
legacy snapshot decoding, explicit-to-system transitions, system language
priority, regional formatting and repeated language switches within one process.
The rendering harness uses the production widget source with Korean and English
process languages, alternating explicit Korean/English and System Default entries.
It covers headings, empty states, shortcut labels and date formatting without
changing the user's preferences. An English process with Korean OS preferences
reproduces the old System Default failure and resolves to Korean after the fix.

## Measured refresh costs

Measurements used optimized (`-O`) DEBUG app builds on the same Mac, with a
read-only export of the local replica and copied state shards. After applying
user-state deletions, the initial library contained 6,167 articles; a refresh
added 107 visible articles and ended at 6,257 eligible widget candidates.
Original article IDs, titles, RSS content and page URLs were retained. RSS
responses were served locally with deterministic latency. Original pages and
thumbnails used the real cache/transport and production per-feed limits.

The window remained in the background at the user's request. Native synthetic
scroll events exercised the actual Magazine. The first exploratory run did not
enable media while inactive and also exercised first-time legacy migration; it
is **not** the media baseline. The comparable runs use v2 content shards and
explicit background media demand:

| Run | Widget recalculation after feed batches (total elapsed) | Refresh worst main-thread stall | Later media browsing: stalls >= 50ms |
| --- | ---: | ---: | ---: |
| `before-nov24-media` | 3,015ms | 115ms | 3 (worst 134ms) |
| `after-widget-nov24` | 568ms | 109ms | 1 (worst 171ms) |
| `after-cards-nov24` | 468ms | 79ms | 0 |

Widget calculations previously discarded tokenizer/vector caches on every
publication. The publisher now owns one controller, adopts other readers'
profile changes, ignores unrelated preference notifications, and schedules work
at utility priority. The widget-only change reduced calculation time without
eliminating UI stalls. `MagazineCardSurface` then gave unchanged cards an
explicit value boundary, retaining their native text/layout subtree while live
thumbnail, category, reading-time and translation leaves remain observable.

The media browsing phases lasted about 50 seconds. They showed 15, 4 and 12
thumbnails respectively. Translation requests ran, but completions differed
(0, 3 and 0) with provider/cache availability. These are sequential diagnostic
samples, not a controlled translation throughput or foreground FPS benchmark.
Network latency, inference warming and background display throttling remain
confounders. Initial native window/library presentation still showed a roughly
276–384ms stall; these results do not claim every startup or scrolling hitch is
eliminated.

The final `verify-activation-nov24` run exercised `refreshOnActivation` on a
restored copy: nine merge flushes, three list publications, and no main-thread
stalls >= 50ms over the 8.69-second measured window. This is a verification of
the ambient refresh path, not a before/after comparison for cold application
startup. A separate background UI check confirmed card rendering, opening a
story and returning to the Magazine. No foreground input was used.

## Map preparation

A separate same-process comparison used 1,084 actual cached reader originals
(7,987,512 characters). The original `RecommendationLibrarySnapshot` path
reparsed every original on every map refresh, even when only reading state or
one new story changed. `RecommendationSnapshotBuilder` retains parsed text by
library, article ID and exact HTML, capped at 2,048 entries / 32 MiB. It drops
removed originals and rejects cancelled work before replacing its cache.

| Pass | Original full reparse | Cached builder | Cumulative parsed originals |
| --- | ---: | ---: | ---: |
| Cold | 2,226ms | 1,857ms | 1,084 |
| Unchanged | 1,828ms | 2.07ms | 1,084 |
| Unchanged again | 1,836ms | 2.22ms | 1,084 |

This SwiftPM DEBUG comparison measures text preparation, **not** complete map
layout or model inference. Every paragraph and original-source membership set
was compared for equality. No model weights, embeddings, network limits or
ranking candidate membership changed.

Run the optional private-data comparison without checking its input into Git:

```sh
NOOK_PERF_READER_HTML=/absolute/path/to/id-to-reader-html.json \
  swift test --package-path NookKit --filter RecommendationSnapshotTests
```

Regression tests also cover cross-reader profile reloads/reset/library switches,
changed and removed original content, cancelled snapshots, widget build reload
policy, and native/universal/malformed executable identities. Private fixtures,
app logs, samples and frame CSVs remain under ignored `perf-data/`, `perf-runs/`
and temporary paths.
