# Flutter / Swift media contract, version 1 with full-field additions

Integrity errors may add `details.failedChecks`: up to 32 exact, code-owned identifiers. Native accepts only bounded known check names and never returns raw check detail, metadata values, filenames or paths. Dart maps only known identifiers to labels and displays at most eight in the optional error guide. Unknown or malformed lists are ignored.

Build 19 adds the owner-approved policy documented in repository-root `docs/METADATA-WARNING-POLICY-2026-10-14.md`. Integrity status accepts `warning`, and individual checks accept `warning` only for the exact retained-metadata allowlist. Warnings are never fully verified. Reports with unchecked evidence or limitations stay incomplete and retain acknowledgment gating. Requested-edit, media and other independent preservation failures remain blocking. Native and Dart validate report consistency and reject unknown warning check names; recovered outputs are requalified from immutable file bytes before export.

Channel: `com.vxtiglitch.metadataeditor/media_v1`, StandardMethodCodec. Swift owns media and opaque session identifiers; Dart never sends paths or media bytes. Return JSON-compatible maps/lists/primitives. Only thumbnail paths created inside the app's cache may cross for display. Native output remains immutable for a frozen processing identifier. No automatic media upload or Photos write is included.

- `capabilities`: `{protocolVersion:1, formats:[jpeg,heic,png,mp4,mov], editableFields:[...], editableFieldsByFormat:{format:[keys]}, videoStatus:device-validation-required}`. Closed native registries determine format-specific writable/removable fields; capabilities do not imply universal media-structure compatibility or Photos UI verification.
- `listSessions`: list of Session maps, most recent first, from a bounded versioned atomic local manifest. Recover original/output references, not active OS operations.
- `importFiles`, `importPhotos`: present native single-file pickers and return Session or null on cancellation. Photos retrieves the authorized original and refuses Live Photos. Files uses coordinated security-scoped copying. Sources are immutable. Name/origin and any original-versus-current limitation are visible.
- `process`: `{sessionId, patch:{make,model,lens:null|string}}` -> updated Session. Empty lens means preserve; otherwise reject video lens requests. Clear the active prior output before starting; retain prior history safely. Core exact camera readback and independent comparisons are mandatory.
- `processMetadata`: `{sessionId,patch:{values:{key:string|number},removals:[key]}}` -> updated Session. Values/removals must be disjoint; validate field types/ranges and reject unknown keys. Recovered outputs require fresh readback and comparisons.
- `importFilesBatch`, `importPhotosBatch`: up to 100 items, return `{sessions:[Session],errors:[{name,message}],canceled:bool}`. Commit successful imports separately; cancellation preserves committed sources. Session limit 100. Original Photos/Live Photo restrictions match single import.
- `exportFilesBatch`: `{items:[{sessionId,processingId,acknowledgeIncomplete}]}` -> `{completed:bool}`. All frozen outputs qualify before the OS multi-file copy exporter opens. Native consumer names are IMG_#### with the original extension. Reject duplicate IDs.
- `loadEditorState` -> map; `saveEditorState:{state:map}` -> null. The SQLite workspace accepts up to 4 MiB of serialized editor state. Legacy file storage accepts 256 KiB. Both enforce depth 12 and bounded lists and maps. Optional `appearance` is `system`, `light` or `dark`; absent/invalid values fall back to system appearance. UI changes take effect immediately, and writes made during a native operation are deferred until it finishes. Appearance is restored before media startup; incomplete state recovery must preserve stored presets/projects during preference saves. Reconcile recovered queue status against actual sessions. Stored paths never become media authority.
- `importPreset` -> validated schema-1 preset map or null; `exportPreset:{preset:map}` -> `{completed:bool}`. Files JSON, maximum 32 KiB; valid UUID/name/typed patch required. Optional profile recipes remain bounded data.
- `verifyOriginal:{sessionId,processingId}` -> `{exactMatch,expectedSHA256,actualSHA256,expectedBytes,actualBytes}` or null. User selects a downloaded iCloud Unmodified Original. Exact match proves that selected file matches frozen output bytes; it does not prove an arbitrary selected file came from iCloud.
- `exportFiles`: `{sessionId, processingId, acknowledgeIncomplete:bool}` -> `{completed:bool}`. Swift verifies the frozen output ID, existence, no mismatch and explicit incomplete acknowledgment before presenting a copy exporter. Completion means Files only; it cannot confirm Safari upload or Photos attribution.
- `cancel`: requests cancellation of the one active operation; importing/processing/export may remain busy until its real native completion. Do not accept replacement work before then.
- `deleteSession`: `{sessionId}` -> null. Delete only app-owned paths when no operation is active; never change provider originals or Photos assets.
- `clearSessions`: null -> null, same constraints.
- `openICloud`: null -> null, opens fixed public `https://www.icloud.com/photos/` in the system browser. No credential capture or undocumented upload endpoint.
- `openUrl`: `{url:string}` -> null. Only HTTPS URLs are accepted; this method does not accept mailto or arbitrary app schemes.
- `openSupportEmail`: null -> null. Opens the fixed `mailto:vxti.dev@gmail.com?subject=Metadata%20Editor%20Support` through public `UIApplication.open`, allowing iOS to use the user's default email app. No attachments or body are added, and the app does not send email. This action is available without media-engine readiness, but is disabled while another operation is busy. A failed handoff returns `email_unavailable` with the address, subject and instructions to install/configure an email app. Handoff success does not prove the user sent a message; compose cancellation happens in the email app and does not change editor drafts or outputs.

Session map: `{id, displayName, origin, createdAt, inspection, details?, notes:[string], previewPath?:string, processing?:Processing}`. Inspection is the canonical MediaInspection JSON (`kind,byteCount,metadata,structure,location?,notes`). `details` contains known readable metadata fields only, no opaque/binary values. Camera metadata comes from native inspection, not guessed filenames or library provenance.

Processing map: `{id, createdAt, patch, outputInspection, integrity, outputDisplayName?:string, autoExportFolder?:string}`. Integrity is canonical JSON (`status:verified|warning|incomplete|mismatch, checks:[{name,status,detail}], limitations:[string]`). `autoExportFolder` is a fixed consumer folder label, present only after a fully verified output is committed and an independent Files copy is successfully saved. Incomplete outputs require explicit acknowledged export; a consumer name alone does not prove saving. Files copies never share a writable hard link with the native frozen output, and collisions never overwrite user files. Return UUID identifiers and ISO-8601 timestamps. Absolute source/output paths remain native-only. Errors use FlutterError codes `busy`, `canceled`, `permission`, `unsupported`, `malformed`, `invalid_argument`, `not_found`, `storage`, `processing`, `readback`, `integrity`, with fixed helpful messages. Error details contain only `stage` and, for OS errors, a whitelisted `nativeDomain` (or `other`) and numeric `nativeCode`; associated descriptions and userInfo never cross the channel.

UI state clears acknowledgments on output/session changes. Native independently validates the processing token and gate; Dart test doubles cannot replace these safeguards. Background media operations must not block Flutter's main thread. Session recovery and cleanup are bounded and sandbox-confined. User media/GPS stay local and excluded from CI.

## Reviewed output name reservations

`reserveOutputNames`: `{sessionIds:[UUID string]}` -> `{sessionId:"IMG_####.EXT"}`. Accepts one to 100 existing, unique source IDs and no other arguments. Native alone generates collision-free names using the source's original supported extension. The response has exactly one name per requested ID. Flutter displays these names in review. Custom names use a separate validated stem API.

Reservations are stored atomically as optional `reservedOutputDisplayName` fields in the native session journal, preserving schema-1 compatibility with older journals. Loading validates the name, extension, uniqueness and separation from existing output names. Repeated review and relaunch return the same reservation. Processing uses that exact name and consumes it only with successful output journal commit. Failed, canceled or interrupted processing retains the reservation. Deleting its project or clearing local projects removes it.

Allocation excludes active/history output names, other reservations, private export names and visible public export names, case-insensitively. An external collision after review fails preparation or processing instead of renaming the reviewed file or overwriting a consumer copy. Integrity checks, incomplete acknowledgments and frozen processing export tokens remain independently enforced.

Flutter treats preparation as a serialized, noncancelable `preparingCopies` operation. Failure keeps review closed and presents native error guidance; unrelated operations wait for completion.
# Zlarp license channel

Production `main.dart` wraps the entire navigator in the license gate. The editor
is mounted only after activation; later locks preserve local editing state.
The separate `com.vxtiglitch.metadataeditor/license_v1` channel exposes `status`,
`refresh` (optional bounded string `key`) and `clear`. Status contains `allowed`,
`reason`, optional Unix-seconds `expiresAt`, and optional `retryAfterSeconds`.
It never returns the license key, signed token, device identity or media data.

Swift validates the pinned Ed25519 signature, algorithm, issuer, product audience,
device, fresh nonce, entitlement and expiry. The Keychain stores the key, signed
receipt and stable random app-specific device identity. Online verification runs
at launch and every six hours while in use; foreground checks and an expiry timer
prevent continued access to an expired receipt. Only a still-valid signed cached
receipt permits temporary offline access. Explicit refusals and invalid responses
lock access. A license change invalidates the old account and in-flight response.

The native media bridge independently requires authorization. Session processing
checks it before and after engine work and before automatic Files saving, outside
the nonfatal automatic-save catch. Export qualification and Files/share presentation
check authorization again. Integrity and acknowledgment rules remain in force.
Diagnostic tests use explicit injected authorizers; production has no bypass flag.
License verification never signs the IPA or proves physical-device installation.

## Locating a missing original

`workspace.reconnectOriginal` receives a versioned session ID, source SHA-256, reviewed name and Photos/Files choice. It returns the matching session or `{canceled:true}`. The picker stages a single file and compares its bytes before admitting it to the workspace. The old queued job must still own that name and digest and have no output receipt. A committed replacement carries its origin ID and reservation together so a lost reply can be recovered without a second import. Flutter replaces only that pending row and its active History entry, then waits for explicit Resume. Completed versions and previous runs stay untouched.

## Workspace v2 acquisition

The channel name remains stable. Generate the versioned commands with
`scripts/generate-editor-wire.py` and check both languages into source control.
`workspace.acquire` accepts exactly `version = 2`, a fresh `requestId` UUID and
`source` equal to `files`, `original` or `edited`. Each reply wraps the original
batch envelope in `{version: 2, result: …}`. Up to 100 selected items share that
request. Messages for rejected items refer to their 1-based selection position.

The only reverse media call is `workspace.importProgress`. Fields are
`version = 2`, `requestId`, `index`, `total`, `phase` and the optional integer
`percent` from 0 through 100. Preparing and inspecting are indeterminate. Copy
percentages count coordinated file bytes. PhotoKit provides iCloud download
progress when applicable. A 100 percent download still requires inspection.
Dart drops malformed, stale, regressing and duplicate updates. Completion uses
the original call, never a progress event. A canceled request can still return
earlier committed IDs for explicit review after reloading the journal.

Choose a unique original resource or explicitly select an available full-size
edit. Never fall back to another version. Live pairs remain unsupported.
The picker provides temporary permissions. Retry reopens it for a fresh
selection and preserves available rows. An interrupted edit processor reuses
the separately persisted frozen plan. File provider URLs, raw library identifiers
and media payloads never enter progress reports.

## Save confirmations

A successful `workspace.deliver` reply contains a Boolean `completed` and a
fresh UUID `receipt` shared by all items in that handoff, even on cancellation.
Swift commits the journal before replying. The editor matches each output and
destination against this receipt and the expected outcome. The native attempt
token stays private. Older rows and automatic copies can omit the receipt.
A missing or stale reply cannot certify a new delivery. Unconfirmed destinations
stay associated with the retained output version across restarts, even with
activity history off. Canceling a later save does not resolve an earlier one.
A Share handoff says only that the receiving app accepted the request.

## File reports

`workspace.inspectFiles` takes version 2 and a fresh request UUID. It shares the
single-flight picker and progress stream. A canceled picker returns zero reports.
Select one file to inspect or two to compare. Reports carry a fresh observation
UUID, last filename, format observed from content, image flag, byte count and a
bounded set of public field triples. An optional PNG is at most 512 pixels on
either side and two MiB. The viewer does not receive a project ID, source URL,
mutable data, or an export receipt. Its JSON and text reports are explicit
actions and can include private metadata.

The native reader coordinates a private copy, bounds import size and removes
the staging directory on return or error. ImageIO may read the first image in a
container even when its structure cannot be edited. The movie reader requires
an unprotected local video track. A report is not a preservation certificate.
A repeated name and a single string with line breaks compare as different
evidence. Reordering identical repeated values alone is ignored.

### Inspect in Photos

`workspace.inspectPhotos` accepts the same version and request ID. A system
picker selects one asset. A canceled picker returns no reports. For a single
image or movie the original resource must be unique. A Live Photo needs
one original still and one original paired motion resource, in that order.
Neither current adjustments nor a third resource substitute for a missing part.
Transfer and inspection run one part at a time, with the same byte and idle
bounds used by imports. A failed second part returns no reports.

The first field in each report identifies the component in the Photos library
group. Public resource counts and subtype flags describe the library selection
separately from embedded metadata. No local Photos identifier crosses the
channel or enters the job journal. The viewer validates the reported component
against its media type and the request route. A Files tag cannot promote a
report into a Photos selection. The editor continues to decline live pairs.

Report inputs and preview files have a separate temporary directory with a
fresh random name for each read. Normal cleanup runs on exit or cancellation.
At first use in a new process only recognized abandoned inspection files
inside the app's private scratch area are eligible for removal.
