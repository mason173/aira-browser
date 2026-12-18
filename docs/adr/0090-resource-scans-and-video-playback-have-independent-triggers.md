# Resource scans and video playback have independent triggers

Accepted 2026-12-16

This decision updates the activation rules in [ADR 0060](0060-media-detection-policy-uses-global-signed-cloud-tuning.md)
and [ADR 0070](0070-video-compatibility-profiles-select-bounded-compiled-recipes.md). The session authority in
[ADR 0059](0059-video-assistant-session-resolution-has-one-evidence-derived-authority.md) remains in effect.

## Context

A player preference used to authorize resource classification, page-end probes and delayed scans after route changes.
This caused work on pages without video. Changing the page's network or media APIs also made unrelated site behavior
harder to reason about. A sign-in failure disappeared in a build with both capabilities disabled. That observation
does not identify a specific hook or explain a server error code.

## Decision

| Event | Work allowed |
| --- | --- |
| Ordinary browsing and route changes | Maintain document identity, retire stale work and preserve basic tab activity signals. |
| Video playback with the player enabled | Observe playback and geometry for the live player. Resolve the session and reachability independently of resource scanning. |
| Opening the visible resource sheet | Take one bounded snapshot. Classify available requests only while the same document and sheet remain active and the document check passed. |
| Tapping Deep scan | Take one bounded snapshot of existing page data and run applicable packaged, read-only site recipes. |
| Requesting a player download | Resolve the current playback target. If its resource is missing, read the media elements once and match the same target again. |

The playback observer and discovery coordinator share a document and route identity through
`BrowserMediaEvidenceCoordinator`. The observer has no scan methods. A resource request or candidate cannot authorize
a takeover. A user script can request only a lightweight refresh in an already visible resource sheet in a regular tab.

Discovery skips known sign-in, verification and payment URLs. Page scripts also check the live document for sensitive
forms before reading it. Scans do not wrap network or player APIs, retain a page-side resource cache, or schedule
retries. Closing the sheet, leaving the foreground, switching tabs or navigating invalidates outstanding reads and
queued validation. An already executing page operation may finish. Late results cannot populate a later scan.

A redirect can reuse a Web node whose scripts were prepared for an earlier URL. The main-frame navigation
event revokes playback access on entry to a sensitive document. Late requests cannot create another channel.
Frame listeners check accessible ancestors before installing or reporting, including in inherited blank documents.
A temporary sign-in form suspends media reporting until the form is gone and playback resumes.

The Weibo passport origins keep the browser's own popup, navigation, file picker, capture and DOM APIs.
Optional compatibility scripts check the live document on both initial injection and page-end retries.
Editing signals there use focus and edit events without sampling form values. Site permissions and native
mixed-content restrictions remain in force. These rules address observed script side effects. Their effect on
server-side login acceptance requires a separate device check.

## Consequences

Scan budgets are cooperative. They cannot preempt an individual browser operation. Transient requests, private
player state and formats available only through a second network request may be missed. A completed deep scan may queue one batch of
known candidates for native validation while the sheet is open. Opening the sheet does not start validation. Explicit downloads and manifest actions have their own lifetimes.

The offline regression checks cover both switches, page script side effects, frame activity, stale callbacks, private
mode, sensitive forms and site recipes. Device sign-in compatibility, rendering latency and energy use require separate
device verification.
