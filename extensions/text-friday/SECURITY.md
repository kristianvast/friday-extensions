# Text Friday: security

Text Friday does **not** have Friday Cloud's sealed-box guarantee. Friday Cloud is built so the operator cannot read your data. iMessage is different: Apple decrypts each message on the receiving device, and that device is the relay Mac, which the operator runs. Use Text Friday only if you trust whoever runs the relay.

## What the relay operator can see

- **Every text and attachment you send Friday, and every reply**, in plain text/bytes, in Messages, `~/Library/Messages/chat.db` and `~/Library/Messages/Attachments` on the relay Mac.
- **Your phone number or Apple ID email**, and the Friday Cloud account it is linked to (uid and email), in `~/.friday-relay/links.json`.
- **Your memory and uploaded attachments, if Cloud context is on.** At link time, the extension mints a context token (365 days) that can use `friday_core_memory`, `friday_recall`, `friday_remember`, `friday_today`, `friday_snapshots`, `friday_chronicle`, and upload/fetch files in Cloud Context. Incoming images, PDFs and voice notes (up to 20 MB) are uploaded to Cloud Context and sealed there with your vault key. The relay stores that token, so whoever holds the relay Mac can read and add to your cloud memory and files until it expires or you revoke it.

## What it cannot do

- It cannot act on your Mac. It has no access to your Mac's screen, files or tools, only the cloud memory tools above.
- It cannot charge someone else's account. Model calls go through the gateway's `/v1/imessage/generate` route, which needs the relay secret. They are charged to the account a code was claimed for, and they stop when that account's invite or daily budget ends.
- It cannot link a phone without your consent. Linking needs a one-time code that only your signed-in Friday can request. Each code works once and expires after 10 minutes.

## What stays in the sealed gateway

Codes waiting to be claimed live only in the gateway's RAM. The gateway never logs message text, tool arguments or tokens. The relay logs only message ids and failures, never message bodies.

## Turning it off

- Text `STOP` to Friday: the relay deletes your link and conversation.
- Revoke the **Text Friday** token on Friday's Account page to cut off memory access, even if the relay still holds it.
- Uninstalling the extension stops new links. It does not unlink a phone that is already connected; text STOP for that.

## Reporting

Report security issues privately to the extension author (see `extension.json`), not in public issues.
