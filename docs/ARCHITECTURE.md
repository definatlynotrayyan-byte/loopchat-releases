# How LoopChat moves a message

1. The Flutter UI calls the controller in `app/lib/controller.dart`. It coordinates local persistence, transport selection, the outbox, contact approvals and notifications.
2. `core/identity.dart` manages a certificate identity. Nearby discovery advertises availability. Discovery alone grants no trust. Compare the verification code with the intended person. `core/secure_channel.dart` checks the certificate fingerprint on the TLS connection. Session code checks saved identities and duplicate message IDs. A copied invitation is a bearer capability and should stay private.
3. `core/account.dart` handles password-derived protection and local account access. Platform-protected storage and the encrypted vault protect persisted account material. A compromised or unlocked endpoint can read displayed data. File exports, system notifications and operating system caches have separate protection.
4. When configured, the online directory handles registration, route authorization and signed requests with nonces. `core/mailbox_crypto.dart` signs and encrypts mailbox payloads with JOSE. The relay handles delivery and receipts. Attachments use chunked authenticated encryption in `core/file_attachment.dart`. The client bounds file metadata and restricts unsafe names. Treat downloaded files as untrusted.
5. The Worker routes paired WebSocket rooms and directory requests. Durable Objects retain directory and delivery state. The server processes public names, membership, moderation state, metadata, routing identifiers and hosted content. Do not assume all server features have the confidentiality properties of encrypted mailbox messages.
6. Calls require a configured LiveKit deployment. The relay issues scoped grants and the client checks the destination against a separately configured origin. Provider infrastructure processes call media. Push providers process notification data. GIF search queries reach the relay and provider, and previews fetch provider media. Link previews contact the chosen site.

The offline path needs compatible hardware and proximity. Remote delivery needs connectivity. Reconnect and retry can recover pending work, subject to retention and service limits. There is no guarantee of instant delivery, continuous background execution or ringing on a powered-off device.

## Review map

Read `core/session.dart` and `core/group_authority.dart` for message and group checks, `platform/online_directory.dart` and `relay/directory.mjs` for the client/server boundary, and `core/android_release.dart`, `core/windows_release.dart` and the Windows helper for update verification. The public tree omits private build workspaces, production configuration, account data and publisher utilities.
