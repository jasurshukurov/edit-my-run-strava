# Edit My Run

This repository contains **Pacefolio**, an independent iPhone app for correcting workout recordings. Import a FIT, GPX or TCX file, fix the distance or GPS track, then export a corrected copy. The app keeps the original file and saved versions in a local SQLite database.

Editing, history and file exports work offline without an account. Strava is an optional destination. The default build supports manual uploads, and [direct upload](#optional-strava-setup) requires separate configuration.

**Try it in the simulator.** Open Guide and choose a sample workout. All screenshots and example recordings use synthetic data. The sample GPS tracks come from generated coordinates or hand-picked public test points. No Health access, Strava account or personal recording is needed.

<img src="Docs/Workout.png" width="197" alt="Synthetic Bay Loop workout with corrected distance and recorded GPS trace"> <img src="Docs/Fix-GPS.png" width="197" alt="Offline GPS editor with a selected position and distance comparison"> <img src="Docs/Recovery.png" width="197" alt="Synthetic phone movement and step count evidence"> <img src="Docs/Automatic-export.png" width="197" alt="Automatic export settings with destinations and sensor options off">

## Build and run

Minimum **iOS 17**. The app uses SwiftUI, Swift Charts, the iOS 17 MapKit SwiftUI overlays, HealthKit and SQLite. Use Xcode 16 or later for the synchronized project groups. The Swift package tests run on macOS 14 or later. ZIPFoundation 0.9.20 is the only app dependency. It is MIT-licensed.

1. Open `Pacefolio.xcodeproj` and select the **Pacefolio** scheme.
2. Choose an iPhone simulator or a signed iPhone and run. The first build resolves ZIPFoundation.
3. To run on a physical device, select your Apple development team in **Signing & Capabilities**, set a unique bundle identifier if needed, and enable HealthKit for that App ID. Select the same team on **PacefolioShare**. Set the extension bundle ID to the main App ID with `.share` appended. Register a shared App Group for both targets, then set the project-level `PACEFOLIO_GROUP` to its identifier. Both entitlements use this group for the incoming file queue. The main target also uses Background Modes → Background fetch for optional Health imports. The usage descriptions are in `App/Info.plist`. A simulator build and the file workflow require no Health or provider authorization. Use `xcrun simctl list devices booted` to get the `SIMULATOR_ID` in the commands below.

```sh
xcodebuild -project Pacefolio.xcodeproj -scheme Pacefolio \
  -destination 'platform=iOS Simulator,id=SIMULATOR_ID' \
  -derivedDataPath DerivedData CODE_SIGNING_ALLOWED=NO build

xcrun simctl install SIMULATOR_ID DerivedData/Build/Products/Debug-iphonesimulator/Pacefolio.app
xcrun simctl launch SIMULATOR_ID com.pacefolio.app
```

### Install on a paired iPhone without a shared App Group

If the team profiles include HealthKit but exclude the shared App Group, use the following commands. Keep the phone unlocked with Developer Mode enabled. The script makes a temporary copy of the project, omits the incoming share extension and its group entitlement, builds the app with automatic provisioning, installs it and requests launch. Files import, opening supported file URLs, outbound sharing and HealthKit remain enabled. The regular project still builds the extension once both profiles include the group.

```sh
xcrun devicectl list devices
Scripts/run-iphone.sh TEAM_ID DEVICE_ID
```

### Automated verification

Run the core tests, the simulator UI suite and the independent Garmin verification as follows.

```sh
swift test
xcodebuild -project Pacefolio.xcodeproj -scheme Pacefolio \
  -destination 'platform=iOS Simulator,id=SIMULATOR_ID' \
  -derivedDataPath DerivedData -parallel-testing-enabled NO CODE_SIGNING_ALLOWED=NO test

PACEFOLIO_FIXTURES_DIR=/tmp/pacefolio-fixtures swift test
python3 -m venv /tmp/pacefolio-fit-check
/tmp/pacefolio-fit-check/bin/pip install garmin-fit-sdk==21.223.0
/tmp/pacefolio-fit-check/bin/python Scripts/verify_fit.py /tmp/pacefolio-fixtures
python3 -m unittest discover -s Server
```

To exercise the optional compatibility test against Garmin’s own chained FIT sample, use this separate test input. It stays outside the project. [Garmin Swift SDK test data](https://github.com/garmin/fit-swift-sdk/tree/21.223.0/Tests/FITSwiftSDKTests/TestData)

```sh
curl -fsSL https://raw.githubusercontent.com/garmin/fit-swift-sdk/21.223.0/Tests/FITSwiftSDKTests/TestData/HrMesgTestActivity.fit -o /tmp/pacefolio-sdk-test.fit
PACEFOLIO_REFERENCE_FIT=/tmp/pacefolio-sdk-test.fit PACEFOLIO_FIXTURES_DIR=/tmp/pacefolio-fixtures swift test
/tmp/pacefolio-fit-check/bin/python Scripts/verify_fit.py /tmp/pacefolio-fixtures /tmp/pacefolio-sdk-test.fit
```

## First run

<img src="Docs/QuickGuide.png" width="212" alt="Quick guide with three sample lessons and import choices"> <img src="Docs/PaceTip.png" width="212" alt="Pace tooltip explaining how pauses affect time"> <img src="Docs/GuidedEditor.png" width="212" alt="Guided correction showing a new pace of 9:32 per mile above Save as copy">

Tap **Guide** (the question mark at the top of the library) to choose a guided example. Tap **Try editing** or **Try fixing GPS** to begin. Each lesson starts from an original sample, even if you practiced before. Saving keeps a copy in the example’s version history. Tap **Preview export** to inspect the result without sending it anywhere.

- **The distance is wrong** opens a full recording. Tap **Try 3.2 mi** in the editor to see the new pace. Try **Elapsed** to include stopped time.
- **My watch stopped early** opens the manual summary editor. Tap **Recover from iPhone** to practice with synthetic steps and distance. You can also type the full distance and leave time unknown.
- **The map looks wrong** opens the route repair tools. Select a point, try **Move** or **Remove**, then compare **Before** and **After**.

Question marks explain the choice beside them. Tap **Got it** to return to your edit. The message above **Save as copy** shows the new pace or explains what’s missing. The guide also links directly to Files, Apple Health and Connections.

Open **Connections** from the library to import Health workouts, manage Health sync, import Garmin files or check Strava sign-in. Automatic export is off on first install. Open a workout or saved version and tap **Export** to choose a destination.

- **Apple Health**. Use **Review Apple Health copy** to send a single file import, corrected version or manual summary with a known start and duration. Review the distance, timing and optional streams. A second workout with overlapping times can affect totals. Health originals are excluded from direct writes back to Health.
- **Garmin Connect**. Save a FIT, TCX or GPX to Files, then use Import Data in Garmin Connect on a computer. [Garmin file import instructions](https://support.garmin.com/en-US/?faq=Ht3ZP52Kju075uKvqTqu99). The official Activity API covers reading completed workouts. Pacefolio provides file export for posting completed activities.
- **TrainingPeaks and other apps**. Share to an installed compatible app with **Open share sheet** or save to Files. [TrainingPeaks web upload instructions](https://help.trainingpeaks.com/hc/en-us/articles/204072994-How-do-I-manually-upload-a-workout-file-into-TrainingPeaks). These handoffs do not confirm acceptance by the destination.

The `Fixtures` directory includes two synthetic FIT recordings, a corrected 3.2 mi version and a sample GPX route for testing Files import. The FIT examples come from [the demo generator](Sources/PaceCore/Demo.swift) and the [round-trip tests](Tests/PaceCoreTests/WorkoutTests.swift).

- **Full recording**. In Library options, open **Synthetic examples → Full recording**. Open **Edit workout**, enter **3.2 mi**, choose **Timer** or **Elapsed**, then open **Distance samples and metadata**. Turn on **Rescale recorded distances** to correct cumulative distances and laps. The demo shows about **9:32/mi** for 30:30 timer time and **9:45/mi** for 31:12 elapsed. Tap **Save as copy → Export → Edited FIT → Save file to Files**. The corrected FIT encodes **5,149.90 m**.
- **Partial recording**. Open **Synthetic examples → Partial recording → Edit workout**. Enter **3.2 mi** and the actual duration if known, for example **31:12**. Leave duration blank to save an unknown-duration summary. Enter the actual start only if known. Save a copy. The **View source recording** link opens the separate partial workout. Export the manual summary as JSON, or choose the original FIT from version history. JSON is a local interchange format for this summary. To enter it manually in Strava, use Strava’s manual activity form with the actual required values.
- **Real recording**. Use **Import workouts** to select one or more files from Files. The app declares FIT, TCX and GPX document types for supported system Open In flows. The share extension stages files from the iOS share sheet in a protected inbox. Open Pacefolio to review per-file results. The picker handles Garmin ZIP archives directly. Import results list individual failures and already-imported files. Library selection can export the filtered collection or any subset.
- **Manual Strava transfer**. Export an edited activity FIT to Files, open the Strava upload page from the export screen, and select the exported file. Compare its accepted distance in Strava. Strava can reject duplicates or calculate distance from the route. [Strava file upload help](https://support.strava.com/en-us/articles/15402066-how-do-i-get-my-activities-to-strava)

## Feature matrix

| Workflow | Implementation and limits |
| --- | --- |
| Library | Search, sport and date filters, source badges, immutable originals, exact SHA-256 deduplication, Apple Health UUID deduplication and review of nearby starts. |
| Workout detail | Timer, elapsed and moving durations when present, derived pace, history, offline route plot, optional Apple Maps tiles, laps, splits and sensor charts. |
| FIT | Activity files with a session, standard and compressed timestamp parsing, CRC and structural validation. Multisport activities can be inspected and exported unchanged. Edited FIT requires one session. |
| Other import | FIT, single-activity TCX and single-track GPX, including bounded ZIP members. Import preserves source bytes and retains the ZIP for successful members. The parser rejects XML entity declarations and reads supported GPX track data and TCX activity data. |
| Correction | Distance, calories, sport, title and notes with preview, undo and versioned copies. Partial coverage uses a separate manual summary. |
| Fix GPS | Move an existing position, exclude a point or range, check suspected jumps and compare before/after. No new times or points. |
| Phone recovery | Partial recording editor estimates distance using authorized iPhone step and walking/running samples. No inferred duration, track or sensors. |
| Automatic export | Opt in separately to an on-device FIT folder and Health writes. Four optional FIT streams, per-version queue, retry and review, no backfill. |
| Shortcuts | Five App Intents for lookup, FIT, folder, Health and pending exports. Sensitive actions require authentication and output confirmation. |
| Strava website | Review validated files, open the official page in a Safari sheet and choose the files yourself. Timed manual summaries use manual entry. |
| Companion apps | Setup guides for WorkoutPort, RunGap and FitnessSyncer. Independent connections and subscriptions may apply. End-to-end delivery is unverified. |
| Reference maps | Draw, import an attached GPX, reuse a previous route or continue a partial track. Export untimed GPX, original attachment or JSON. |
| Advanced editor | Open the clock menu on a workout to choose trim boundaries at recorded timestamps, recalculate from selected continuous GPS sections, or merge recordings with separate overlap preferences for route, sensors and totals. Incomplete evidence yields unknown totals. Timeline edits support filtered FIT or export using JSON or compatible CSV, TCX and GPX. |
| Original and edited exports | Original bytes, original ZIP, edited FIT, filtered FIT, TCX, GPX, CSV, JSON, Save to Files and iOS share sheet. A batch uses one compatible format and previews the selected count. |
| Health import and write | Separate permission requests. Import reads authorized workouts and optionally associated heart rate and route samples. Export writes an imported or corrected summary and available authorized heart rate, timer events and routes. An ambiguous Health write remains blocked for manual reconciliation. Device permission, workout duration and route association checks remain outstanding. |
| Direct Strava upload | Build-time opt-in with registered app credentials and an HTTPS OAuth exchange service. Explicit confirmation, Keychain storage, upload ledger, status polling, duplicate and rate-limit feedback, and reconciliation by upload ID or external ID. Mock-tested API state handling. Live OAuth and live uploads remain unverified. |
| Garmin Connect | FIT and ZIP file import works without credentials. Direct account integration requires official Garmin approval. Garmin lists backfill as an Enterprise-access feature. [Garmin Activity API](https://developer.garmin.com/gc-developer-program/enterprise/activity-api/) |
| Sync rules | Library options → Sync rules enables Apple Health to local library import for new workouts of one sport or all sports. Heart rate and routes are individually optional. It persists an anchored query checkpoint, resumes on app activation and requests best-effort background refresh. |
| Incoming share extension | Accepts up to 20 files at a time for validation on the next app activation. Requires the shared App Group entitlement on both targets. Verify share routing and file-provider behavior on a signed device. |
| Other providers | Use the share sheet or manual file upload for TrainingPeaks and compatible apps. No other live account integrations have been verified. |

## New workflows and device checks

### Add or complete a route

<img src="Docs/AddRoute.png" width="238" alt="Four ways to add a reconstructed route"> <img src="Docs/CompleteRoute.png" width="238" alt="GPS track in orange and user extension in blue with separate route estimate">

Tap **Add route** when GPS is missing. With an existing track, use **Complete or add a route**. The clock menu also opens these tools. On a separate manual summary you can still start with the original partial track.

1. **Draw a route** opens the map with a place search and a location arrow. Select a matching place or tap the arrow to center on a one-time location fix. Tap your start directly on the map, then tap each turn. Drag to pan and pinch to zoom. **Redo** restores a point you just undid. **Undo** removes the last tap, including all the bends of a snapped segment. Fit the whole route with the diagonal arrows. Use the three dots for decimal coordinates or an offline preview.
2. **Complete route** starts at the last GPS point of this recording or the original source for a manual summary. The addition is blue. Undo removes a point you added. Existing gaps remain open.
3. **Reuse a workout** offers another library entry’s latest version containing a path. Check the preview before saving. Only the shape is copied. No timestamps or measurements from that workout are transferred.
4. **Import GPX** reads one GPX track with one or more segments or one planned route. Try [the included sample](Fixtures/reference-route.gpx) in this picker. The attachment limit is 12 MB and 50,000 points. Missing or invalid coordinates cause an error. The original GPX bytes are retained with the saved version.

Compare the **Route estimate** with **Workout total**, then tap **Save as copy**. The map is an untimed reconstruction. It leaves duration, sensor samples, distance, splits and measured GPS unchanged. Change the total separately with **Edit workout**. Use **Edit or replace route** to revise the saved map and version history to go back. A trim, merge or recorded GPS distance recalculation leaves the reference map on the previous version.

**Export** defaults to **Reconstructed GPX** for a single version with an attached map. The file contains an untimed track with a reconstruction label and separate segments. JSON includes the map and workout together. **Attached GPX original** retrieves the exact GPX you attached, which can contain additional identifying information. Activity files, Strava activity uploads and Health writes exclude the reference map.

### Place search, location and Snap to roads

**Straight lines** works offline. **Snap to roads** requests a walking path between successive taps, or a cycling route for rides. Snap to roads starts on when a routing endpoint is available. The first routed segment asks for permission. Allow a single edit or remember the service for future edits. Route options → Ask before routing again clears the saved permission. Choosing Use straight lines places the pending point without contacting the routing service. Suggested paths are estimates. A new drawing’s first pin can move onto a nearby road. Existing GPS coordinates stay fixed. If a request fails, try another point, retry, cancel or explicitly use a straight line. Short connectors to an existing track may be straight. The route length is independent of the workout total. The reconstructed file has no estimated times or invented measurements.

**Privacy**. The location arrow uses [Core Location’s one-time request](https://developer.apple.com/documentation/corelocation/cllocationmanager/requestlocation()) after a When In Use permission request. No background tracking is enabled. A fix or search result only moves the map. Apple Maps provides map tiles and search suggestions as you type. Search requires connectivity. Apple Maps place results are transient. Route coordinates can reveal personal locations. With snapping enabled, each new segment sends its two endpoints and routing options to the displayed Valhalla host over HTTPS. The app sends no workout identifiers, recorded times, heart rate or other sensors in those requests. Computed paths are saved locally only with a copy. The editor, detail view and GPX include [OpenStreetMap attribution](https://www.openstreetmap.org/copyright).

**Release setup**. Debug builds can use the [Valhalla public demo](https://github.com/valhalla/valhalla#demo-server) for light development testing. For a distributed build, set the Xcode build setting PACEFOLIO_ROUTING_URL to a production HTTPS Valhalla route endpoint (including /route) with permission to save and export path geometry. Release has no default public demo endpoint. Document the chosen host’s privacy and retention practices before distribution. This is an optional service. Offline editing, import, manual drawing and export remain available without it.

**Device checks**. In Draw a route, deny location and verify manual search still works. Allow While Using the App in Settings and tap the location arrow. Verify the map recenters without adding a point. Search a shared place name, select a specific result and pan to fine-tune. Tap an off-center starting point, check that Snap to roads starts selected and tap the next turn. Check the path, undo it, then try a ride. With networking off, confirm a routing failure offers a straight line and that Cancel leaves the route unchanged. Save a copy and reopen it. Compare the source GPS and workout totals, then inspect Reconstructed GPX for attribution and absence of timestamps.

**Optional test**. Run `PACEFOLIO_LIVE_ROAD_TEST=1 swift test --filter RoadRoutingTests.testLiveDemoServiceOnlyWithExplicitOptIn` to send a single pair of synthetic public test points. For offline response decoding, set PACEFOLIO_ROAD_FIXTURE to the saved polyline6 JSON response for the same points. Both tests skip by default.

### Repair a route

1. Open **Full recording → Fix GPS**. Tap a position in the offline plot or use Map for a street reference. Inspect an isolated jump suggestion when available. Move an existing point, nudge it in five-metre increments, or exclude a point or range. Compare **Before** and **After**, then undo and reset. The jump detector proposes out-and-back spikes for review. It never changes a route automatically.
2. Save a copy and check the route, gaps, measured heart rate and original timestamps. Check the original in the history menu. Moving points leaves total distance and measured speed alone. **Recalculate distance** is a separate action for continuous sections you trust.
3. Export a corrected FIT, reopen it and check the changed points. Regular edited FIT preserves raw structure, including vendor bytes and auxiliary positions in source summaries. For location privacy use **Filtered FIT** with GPS off. GPX preserves gaps with separate track sections. External apps may still draw across missing points. A missing GPS track cannot be recovered from steps.

### Estimate a partial run

Open **Partial recording → Edit workout → Recover from iPhone → Show example history**. The synthetic window has 5,280 steps and 5,088 metres. Review the distance and confirm it. Leaving duration blank saves a draft. To enable transfer, enter actual start and full duration. These are independent from the phone sample search window.

On a real partial run, choose **Partial recording** in the editor, specify a window of at most 24 hours and select **Read iPhone history**. Test both allowed and denied Steps and Walking + Running Distance access. Choose one phone source. The app excludes overlapping, manually entered and boundary-crossing samples and ignores watch sources. Check the coverage chart, gaps and unrelated walking. Either use the combined walking and running distance or provide a known length per step. Never add the partial watch distance to the whole phone estimate. A confirmed estimate saves the search window and relevant totals, not raw Health samples, in the revision and its JSON. No synthetic route, duration, heart rate or laps are generated.

### Automate exports

1. In **Connections → Automatic export**, select **Automatic FIT export**, use the default **On My iPhone → Pacefolio → Outbox** or select a private local folder, choose triggers and sensor switches, then tap **Save settings**. If the folder moves, select it again. Files are available to people and apps with access to that folder. Avoid shared or cloud-synced folders. Automatic export rejects iCloud destinations. The library remains under Application Support. The Files-visible Documents folder contains only intentional outputs and temporary website copies.
2. Import a real timed file and save a correction. Inspect the generated FIT with GPS, heart rate, power and cadence turned off and on. **Filtered FIT** rebuilds standard messages from the selected version. It retains supported timing, sport, totals, distance, speed, available laps and timer events. GPS includes elevation. Times round to seconds. Opaque developer bytes, separate high-resolution messages, splits, device IDs and text are excluded. A summary-only FIT can be rejected by services that require records.
3. Turn on Apple Health independently. Test write authorization, denial, and a revoked sample permission. Health receives available summary fields, supported timer events and selected route and heart rate. Cadence and power switches apply to FIT. A Health-sourced entry never automatically writes to Health. Folder export of a Health source needs a separate opt-in. Built-in examples stay out of the queue.
4. Timed manual summaries, edited route positions and potential repeats require review. Open **Review exports** on the library, a destination on the workout, or **Connections → Automatic export → Outbox**. Confirm, skip or retry. A new version supersedes unprocessed older copies. Reconfiguring rules holds pending items for review or cancels disabled destinations. No historical backfill. Quit during export, reopen and verify only one file for each revision. A changed file with the same name must stay intact. Health writes with uncertain results are blocked pending inspection. App activation resumes work and iOS background refresh is best effort.

### Shortcuts and companion apps

In Shortcuts create a new shortcut, search for **Pacefolio**, add **Get Latest Corrected Workout** and pass its ID into **Export Workout as FIT**, **Save Workout to Folder** or **Save Workout to Health**. The Health action accepts saved copies. Leaving the ID blank uses the newest save by revision date. **Get Pending Exports** returns distinct IDs to inspect. Try a cancelled confirmation, a missing ID, a real corrected copy, a draft and a second save. The optional stream choices in Automatic export also apply to these actions. No companion login is needed to run the local actions.

Choose one path in **Connections → Set up a companion app**. Test with one private, non-duplicate workout and inspect the result in the destination. Background timing, acceptance and pricing belong to the chosen service. Pacefolio cannot configure another app or verify its success. No companion has been linked or tested live.

- [WorkoutPort](https://apps.apple.com/us/app/workoutport-sync-to-strava/id6779691091) or [RunGap](https://rungap.zendesk.com/hc/en-us/articles/115004348594-Using-Auto-Sharing-with-RunGap) can use Health as a source. Limit the rule to the intended records. Strava’s own [Apple Health connection](https://support.strava.com/en-us/articles/15402024-apple-health-and-strava) skips third-party writes.
- [FitnessSyncer](https://www.fitnesssyncer.com/support/fitnesssyncer-app) can watch a local folder. Use only Outbox and [set its destination](https://www.fitnesssyncer.com/support/strava) separately. Avoid watching the entire Documents or Uploads folder.

### Website upload

For a timed file use **Export → Strava → Prepare files and open Strava**. Review the group of up to 15 files and its random prefix. In Safari, sign in directly, use the site’s file picker and choose **On My iPhone → Pacefolio → Uploads**. Verify the account, files, distance and visibility before saving. Manual summaries open a separate entry page. Web uploads have no API receipt. The app cannot read the browser session or mark these as accepted. Test cancellation, the external browser fallback and cleanup on Done. After a forced quit, remove leftover copies in Uploads through Files. [Strava batch instructions](https://support.strava.com/en-us/articles/15402173-how-do-i-bulk-upload-activities-to-strava)

## FIT compatibility and data preservation

Garmin provides an official Swift SDK with a generated profile and encoder and decoder. Pacefolio uses a small Swift reader and targeted byte patches for edited FIT. This retains local definitions, unknown message types, raw fields, developer field definitions, data IDs and developer payloads even when the app cannot interpret them. The official Python SDK is used independently in the verification script and is not shipped. [Garmin FIT protocol](https://developer.garmin.com/fit/protocol/), [Garmin FIT Swift SDK](https://github.com/garmin/fit-swift-sdk), [Garmin FIT Python SDK](https://github.com/garmin/fit-python-sdk)

- The reader checks each FIT section’s length and checksums. It supports chained auxiliary sensor sections and preserves their bytes. High-resolution HR messages outside the standard records remain in the FIT files. The reader maps standard record timestamp, GPS, altitude, distance, measured speed, heart rate, cadence and power. It also maps session summary and local offset where available, lap summaries, split summaries for inspection by interval, and event type/action. FIT fields outside this mapping remain available in the original file and byte-preserving edited FIT.
- Summary-only correction changes the session total and the available session average speed fields. Track distance and lap distances can still disagree with the summary. Average speed fields are recomputed using FIT timer time, while the displayed pace uses the chosen basis.
- Rescaling updates supported record cumulative distance, lap/session distances, segment laps and FIT split and split-summary distances. Lap rounding is distributed across cumulative boundaries. The rescale requires monotonic records, a close final distance, and compatible lap totals. FIT precision is 0.01 m. Session, lap and split average speeds are derived using their recorded timer durations where available. Record speed and enhanced record speed, peak speeds, coordinates, timestamps, heart rate and other sensor bytes are preserved. Device-specific fields, speed zones and specialty metrics may still reflect the original recording.
- FIT with packed speed/distance can be inspected. The app blocks edited FIT stream scaling for packed fields and for missing, inconsistent or unsupported structures. The editor and exporter show an explanation. Activity recordings with incomplete file payloads or invalid CRCs produce import errors. A valid file of a shortened workout is a separate case and imports normally.
- The local library and JSON can carry entered title and notes. TCX carries notes and supported timed samples. GPX carries recorded locations, segments, available times and elevation, with title and notes. GPX cannot carry the corrected distance total. CSV carries sample rows in SI units. The export sheet describes each format’s omissions before handoff.
- Originals and SQLite are protected by iOS file protection and excluded from automatic backup. Export files use protected temporary storage. Apple Maps can fetch map tiles when explicitly opened. The app has no analytics.

## Provider data handling

- **Apple Health** supports individual read and write grants. HealthKit reports denied reads much like empty results. The app saves authorized imports locally for workout review, with optional heart rate and routes. Stopping sync leaves saved copies in the library. Only an explicit user action exports or transfers a copy. The library is excluded from iCloud backup. Review HealthKit disclosures and obtain any required permissions before distribution. [HealthKit privacy](https://developer.apple.com/documentation/healthkit/protecting-user-privacy), [App Review Guidelines §5.1.3](https://developer.apple.com/app-store/review/guidelines/)
- **Garmin** inputs are user-supplied files. API access, redistribution, backfill and retention under a developer-program agreement require an approved account and review of its terms.
- **Strava** is an upload destination. Activity responses serve only the connected athlete's verification. Result distances are displayed in memory. They are excluded from local exports. No activity history is copied into the library. Check the current seven-day maximum cache window, removal of deleted resources, disconnection handling and production privacy requirements before enabling this integration. [Strava API policy §6](https://www.strava.com/legal/api_policy)

## Optional Strava setup

The default build offers manual file uploads. With the configuration below, open **Connections → Connect Strava**. Review the athlete and selected version in **Export** before confirming each send. Activity files use the asynchronous upload API. A manual revision with an entered start and duration uses [Create an Activity](https://developers.strava.com/docs/reference/#api-Activities-createActivity) with only the title, sport, local start, elapsed seconds, distance in metres and Only Me visibility. No original file is sent with a manual activity. Confirm results in the athlete account. The manual endpoint has no external upload ID, so after a timeout Pacefolio blocks a second post for that revision and directs you to review Strava. Never infer acceptance from nearby start times.

Configure direct upload only after registering this app, reviewing Strava’s API agreement, policy and brand requirements, and obtaining the appropriate capacity for your intended audience. Current developer documentation describes single-athlete setup, standard-tier capacity and review for wider access. The provider’s data retention and deletion rules apply to the direct integration. This implementation keeps local revision submission decisions and avoids downloading Strava routes or streams. Provider result identifiers are cleared after six days when the app next checks the ledger, and on disconnect. Status checks for pending upload IDs can resume on launch or background refresh with a valid token. A new file submission always needs confirmation. Public deployment still needs an end-to-end retention and deletion review. [Strava getting started](https://developers.strava.com/docs/getting-started/), [API agreement](https://www.strava.com/legal/api), [API policy](https://www.strava.com/legal/api_policy)

1. Set Strava’s callback domain to the hostname of your HTTPS OAuth exchange service. The app callback is `pacefolio://<hostname>/oauth`.
2. Run `python3 Server/strava_oauth.py` with `PACEFOLIO_STRAVA_CLIENT_ID` and `PACEFOLIO_STRAVA_CLIENT_SECRET` provided by your server secret store. The service listens on localhost port 8765 by default. The HTTPS reverse proxy should allow only the three `/oauth/` POST endpoints, enforce body and request-rate limits, and disable payload and query logging. Use one worker for the in-memory, single-use state store. The server handles OAuth exchange only.
3. Set the app build settings `PACEFOLIO_STRAVA_CLIENT_ID` and `PACEFOLIO_STRAVA_OAUTH_SERVER` to the public client ID and the full HTTPS service base URL. Keep the secret on the server. Confirm **Review direct Strava upload** appears for compatible export formats.
4. Test with a private synthetic workout in the registered athlete account. Grant `activity:write` and `activity:read_all`. The latter is used to verify private uploads and reconcile timeouts. Validate granted scope, denied consent, expired token refresh, rate-limit feedback, duplicate handling, status after a force quit, an accepted Strava distance that differs from the requested total, and disconnect. A timed-out submission remains blocked from resubmission while its outcome is uncertain. [Strava OAuth](https://developers.strava.com/docs/authentication/), [Strava upload API](https://developers.strava.com/docs/uploads/), [Strava rate limits](https://developers.strava.com/docs/rate-limits/)

5. Create a private manual post from a disposable partial recording with a user-entered start and full duration. Check the activity time, sport, distance and Only Me visibility in Strava. Confirm there are no route points, heart rate or laps and that posting again is blocked after relaunch. Leave duration blank on a second summary and confirm the post action is unavailable.

## Device verification

For a compile-only device check without a provisioning profile, run the following command. Use a signed build for the steps below.

```sh
xcodebuild -project Pacefolio.xcodeproj -scheme Pacefolio -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath /tmp/pacefolio-device-build \
  CODE_SIGNING_ALLOWED=NO build
```

1. Install the signed build and copy the generated FIT fixtures and a Garmin ZIP to **On My iPhone**. Enable Airplane Mode, import a valid FIT alongside a corrupt file, and check that the valid one imports and the corrupt one reports an error. Try Open In from Files for a FIT and import the ZIP via the picker.
2. Correct the full fixture using both timer and elapsed bases. Save rescaled and summary-only revisions. Open the original from History and verify its distance, coordinates and measured heart rate. Save the edited FIT to Files and re-import it. Expect 3.20 mi and an exact-byte duplicate on its second import. Check the share sheet and save an original, a corrected FIT and a selection of multiple workouts.
3. Create two partial-workout copies, one with a valid full duration and another with duration blank. Check JSON and the partial source. Confirm that neither manual copy has route samples, laps or splits.
4. Try dark mode, the largest accessibility text sizes and VoiceOver. In Guide, open the full workout example and tap Try editing. Open the pace help button and dismiss it with Got it. Confirm that the distance field stays editable and the whole tip is readable. Check the edit preview, sliders, format picker and export footer.
5. In Apple Health, use a disposable workout with an associated route and heart rate. In Pacefolio request workout read access with the extra switches off, then reopen the import sheet and request heart rate and route access. Check authorization denial and an empty result. Revoke access and request again. Check route absence for an indoor workout. For a corrected copy, authorize writes separately, then inspect the workout duration, associated route and heart rate in Apple Health. Repeat the write and re-import to verify the ledger and app-origin filter. [Apple HealthKit](https://developer.apple.com/documentation/healthkit), [Apple workout routes](https://developer.apple.com/documentation/healthkit/creating-a-workout-route)
6. For the full App Group build, share both input fixtures from Files → Share → Pacefolio. Confirm the count, then open Pacefolio and review the individual outcomes. Try an unsupported file alongside a supported one.
7. Enable **Sync rules** for runs with route and heart rate off. Add a new run and ride to Health, then reopen Pacefolio. Only the run should import. Relaunch and verify deduplication. Disable the rule and verify that later runs stay out. Test best-effort refresh with Background App Refresh enabled, including resuming after a locked-device read failure. [Apple background tasks](https://developer.apple.com/documentation/backgroundtasks/bgtaskscheduler)
8. For live Strava use, follow the separately configured Strava test above. For live Garmin account access, obtain developer-program approval and verify consent, available history and permitted use with the official documentation for that account.

Product references for scope and workflow were RunGap and Fix My Workout. Pacefolio’s name, branding, navigation, screens and code are original. [RunGap](https://apps.apple.com/us/app/rungap-workout-data-manager/id534460198), [Fix My Workout](https://apps.apple.com/us/app/fix-my-workout-health-editor/id6758863304)
