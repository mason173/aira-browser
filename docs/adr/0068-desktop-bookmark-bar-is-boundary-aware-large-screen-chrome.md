# Desktop Bookmark Bar is boundary-aware Large-Screen chrome

Accepted

The Desktop Bookmark Bar is a device-local, Large-Screen browser-chrome surface. It is enabled by default and remains visible across ordinary Browser Home, Web, and native management scenes. The compact row shows direct children of the current privacy boundary's Bookmark Toolbar collection, with a leading management entry and trailing overflow. Home Shortcuts remain separate.

## Consequences

- The feature is absent from Phone Shell and existing chrome-less WebApp/fullscreen/native-takeover presentations.
- Visibility is device-local and does not participate in Personalization Sync.
- The bar and the desktop Bookmark Manager share one stored order for the same folder. Manual sorting in the manager allows folders and links to interleave. Search results and automatic sorts do not accept positional drops.
- Large-Screen presentation code owns rendering and event forwarding. Bookmark repositories and browser intent owners remain the sources of truth for data and navigation.
