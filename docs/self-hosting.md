# Personal Server

Aira Personal Server is maintained in this monorepo under
[`services/personal-server`](../services/personal-server/README.md). It is designed for one person who controls one server
and pairs multiple devices.

It deliberately has no registration, password accounts, user directory, organizations, roles, membership, billing,
referral, Huawei identity, or Aira production control plane. Device pairing issues revocable per-device credentials;
Huawei tokens and IAP receipts are never sent to a Personal Server.

The v1 server supports:

- Bookmark Sync v3
- incremental History Sync v1
- Personalization Sync v2
- Novel Bookshelf Sync v2
- Page Push v1 with short-lived per-desktop delivery and acknowledgement
- Cross-device Tabs v1 with short-lived phone/desktop presence snapshots
- Docker/Compose deployment and health checks
- SQLite migrations, online backup, validated restore, credential rotation, and revocation

Follow the [Personal Server README](../services/personal-server/README.md) for deployment, reverse proxy/TLS, pairing,
upgrade, backup, and recovery.
In Aira Browser, open Sync, choose Personal Server, enter the HTTPS server URL, and pair with the server pairing code.
Use that same code for each Aira-sync installation. The paired phone
and desktops can then use the same server for sync, Page Push, and Cross-device Tabs without an Aira account.

Disconnecting a Personal Server removes its device credential and instance configuration from the client. It does not
delete local browser data.

If the phone's credential stops working, choose **Pair again** in the sync error dialog or open
**Sync > Manage self-hosting**. Check the server address and enter the server's current pairing code.
If you rebuilt the server at the same address, Aira shows the previous and new instance IDs. Confirm only if you
recognize the change. After pairing with a replacement instance, select **Self-hosting** in Sync settings to resume
sync. Renewing a credential on the same instance keeps your sync settings. Neither path requires reinstalling Aira.
