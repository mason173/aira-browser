# Web features start on document events

Accepted 2026-12-18

This extends [ADR 0090](0090-resource-scans-and-video-playback-have-independent-triggers.md)
to the regular hosted Web surface. It supersedes the earlier sign-in exception for editing signals.
The native diagnostic Web view stays independent.

## Evidence and limits

A sign-in worked in the minimal Web view. The same site also failed in the full browser with both media
features off. The navigation path and session state varied. These observations justify reducing page-side
changes across the browser. They do not establish what a remote error code means or which change affects it.

## What other browsers do

| Source | Relevant design | Aira decision |
| --- | --- | --- |
| [Chromium for iOS, JavaScript features](https://github.com/chromium/chromium/blob/main/ios/web/public/js_messaging/README.md#L24-L123) | Features declare injection timing and reinjection behavior. Execution can wait for an event or a native call. | Keep explicit activation conditions and distinguish the cost of registering source from executing it. |
| [Chromium, WebContentsObserver](https://github.com/chromium/chromium/blob/main/content/public/browser/web_contents_observer.h#L834-L856) | The engine reports media start and stop events. | Prefer native lifecycle events. ArkWeb player creation alone does not establish that playback started. |
| [Mozilla Readability](https://github.com/mozilla/readability#isprobablyreaderabledocument-options) | A cheap and imperfect readerability check can precede full extraction. | Sample a bounded number of nodes before automatic novel and comic extraction. Preserve manual reading. |
| [Brave, adblock-rust](https://github.com/brave/adblock-rust/blob/master/src/engine.rs) | The engine can prepare URL-specific cosmetic rules and look up selectors for newly encountered classes and IDs. | Keep filtering under its own policy and avoid sending cleanup to a never-active filter runtime. |
| [Chrome content scripts](https://developer.chrome.com/docs/extensions/develop/concepts/content-scripts) | Extensions can constrain origins and frames and run in an isolated JavaScript environment. | Retain user-specified scopes. A closure in a page does not confer browser-enforced isolation. |

These sources describe different engines and APIs. Aira owns its own policy for authentication, verification
and payment pages. The policy is a compatibility heuristic. A matching route can contain ordinary content and
a form can appear after a script has already started.

## Decision

`WebDocumentScriptPlan` assembles the browser helpers and preserves the items selected by the existing
site, permission, media, ad filtering and user script owners. `WebDocumentInjectionPolicy` supplies common
URL and field checks. Native scheduling checks the destination. Scripts also check the receiving document
and accessible ancestors when appropriate. A redirect can reuse a plan prepared for a different URL.
No form values are required. Explicit blocking policies and user-selected scripts keep their own scopes.

| Trigger | Behavior |
| --- | --- |
| Ordinary document start | Install bounded edit and first-play listeners. Preserve native popup, History, file picker, screen capture, media and DOM prototype behavior. Keep the Bing search compatibility fix scoped to its two HTTPS origins. |
| A main-frame [navigation commit](https://developer.huawei.com/consumer/cn/doc/harmonyos-references/arkts-basic-components-web-i#loadcommitteddetails11) | Treat same-document entries, replacements and history traversal as native events. A subframe cannot update the tab URL. |
| First play | Defer controller work until the synchronous proxy returns. Check the controller, route, document ticket and live media again. Start the basic playback tracker or the enhanced player once. A ticket correlates work and grants no authority. |
| Playback in an embedded document | With takeover enabled, the frame bootstrap can relay a child request. Playback listeners wait for first play. The native queue notifies the target only when a command is pending. Page hiding suspends work and restoration rechecks eligibility. |
| Resource sheet or Deep scan | Follow ADR 0090. Opening a sheet and explicitly requesting a deep scan are independent of playback. |
| Quiet page | Sample the toolbar theme and coalesce later changes. Limit automatic reading checks on unknown sites to two passes over up to 160 leading and 80 trailing elements each. |
| Failed HTTP resource on HTTPS | Retry the selected eligible resource once over HTTPS on a trusted error. Do not walk the DOM or patch shared setters. CSS backgrounds and standalone posters can remain unavailable. |
| Restricted document | Skip optional startup and late probes where detected. Keep native site permissions. Browser proxies, explicit user rules and startup identity signals while user script readiness is unresolved may still exist. |

The current ArkWeb [document script rules](https://developer.huawei.com/consumer/cn/doc/harmonyos-references/arkts-basic-components-web-i#scriptitem11)
and [controller execution API](https://developer.huawei.com/consumer/cn/doc/harmonyos-references/arkts-apis-webview-webviewcontroller#runjavascript)
do not expose a frame ID argument for directing a late script to one cross-origin player. With takeover enabled,
each matching document still receives the frame script. Revisit this if targetable frame execution becomes
available.

## Embedded video commands

A playing frame registers its route through its immediate parent. Each parent maps the runtime ID and document
channel to a live child. An intermediate frame may host a local video and forward another video's commands.
A sibling cannot take over a live registration. Fullscreen changes reuse the same path. Resize and scroll
events share one pending paint callback per active host. Exiting or disabling takeover cancels the callback
and restores saved styles.

The native queue defers delivery until the synchronous bridge call has returned. The top-level host forwards
only a frame ID, channel ID and request ID. No executable content or control key travels in the notification.
The target verifies its document and fetches the matching native command using its control key and the request
ID. The first successful read consumes the command. An unclaimed request gets at most three additional notices
at 100, 400 and 1,200 ms after the initial attempt. Acknowledgements must match the pending request, and the
queue retains a 3.5 s timeout. Replacing the controller or document invalidates old requests.

During playback, media time updates supply the activity signal at most every eight seconds. There is no
recurring command timer during playback or pause. A late bridge can still require bounded handshake retries.

An active fullscreen player tracks progress and playback rate from media events. A successful layout check
goes idle. Viewport changes, removed elements and interrupted playback can trigger recovery. Unresolved layout
or replacement failures stop after 40 checks spaced 180 ms apart. A later playable replacement can wake the
session again. A failed attempt to resume playback has a separate limit of eight attempts. Explicit pause
suppresses automatic resume. Closing the player removes its event bindings and cancels pending recovery.

Edit `MediaVideoFrameProbeSource.ets` and run `node scripts/generate-aira-media-video-frame-probe.cjs`.
The generator resolves the same document policy and health reader used by the main player. Terser removes
formatting and shortens local names, preserving object properties and control flow. The application uses
the generated literal with the localized error text filled in. CI verifies it with `--check`.

## Regression budget

Run `node --test scripts/check-aira-{web-frame-isolation,login-frame-isolation,frame-command-events}.cjs`
to exercise the plan, script generators and native queue
against a local synthetic document. Use a ready regular profile, no filters or user scripts, default appearance,
swipe navigation off and no playing media. Count registrations on window and document during synchronous
script execution only. Execute even origin-scoped entries to test their internal guards.

| Measurement | Prior startup | Event-driven startup | Takeover off |
| --- | ---: | ---: | ---: |
| Registered items | 13 | 6 | 5 |
| Registered JavaScript characters | 125,689 | 44,983 | 21,989 |
| Listener registrations | 53 | 14 | 11 |
| Timers and frame requests | 8 | 0 | 0 |
| Mutation and resize observers | 4 | 0 | 0 |
| Added Aira window properties, excluding native proxies | 18 | 3 | 1 |

The frame script accounts for 22,994 characters in the fixture, down from 50,513 before the command and
build changes. The fixture uses the resource key for the localized message. Actual size varies by locale.

Replaying the regular plan on the sign-in and checkout fixtures adds no measured listeners, scheduled work,
observers or Aira window properties. This budget excludes later theme sampling, native bridge registration,
layout and network costs. It cannot establish device temperature, frame rate or real account acceptance.
Manual checks should include first play in a cross-origin frame, back navigation, a late chapter list and
file saving on a site that uses feature detection. Aira no longer wraps screen capture to infer tab activity.
