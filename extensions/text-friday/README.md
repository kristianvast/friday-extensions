# Text Friday

Users text Friday over iMessage from their phone. A spare Mac, signed into Messages as Friday's own Apple ID, runs the relay. The relay reads new texts from Messages, sends each linked user's text to Friday Cloud, and replies in Messages. Friday answers from Friday Cloud using the user's cloud memory, so the user's own Mac can be off. Read [SECURITY.md](SECURITY.md) before running it.

## For users

1. Install **Text Friday** from the Extensions page.
2. Ask Friday "text Friday" (or "connect iMessage"). She gives you a 6-character code and an address.
3. Text the code to that address from your phone within 10 minutes. Friday replies that you're connected.

Turn on **Cloud context** first if you want Friday to know you in texts: the extension then hands the relay a memory token (365 days, revocable on the Account page). Images, PDFs and voice notes you text Friday are uploaded encrypted to Cloud Context so your Mac and phone can open them alongside the saved note. Texting `STOP` disconnects that phone.

## Running the relay (operator)

On the spare Mac:

1. Sign into Messages with Friday's Apple ID only: no personal account.
2. Install Bun, and clone this repository.
3. In Secret Manager for the gateway project, create `friday-imessage-relay-secret` (a long random string) and `friday-imessage-address` (the address users text, such as Friday's Apple ID email or phone number). Redeploy the gateway box.
4. Write `~/.friday-relay/config.json` (mode 0600):
   ```json
   { "gateway": "https://gateway.friday.vastveit.dev", "secret": "<friday-imessage-relay-secret>" }
   ```
   Optional keys: `context` (defaults to the gateway URL with `gateway.` replaced by `context.`) and `model` (default `gemini-4-hydrogen`).
5. Give the Bun binary (`which bun`) **Full Disk Access** in System Settings > Privacy & Security, so it can read `~/Library/Messages/chat.db`.
6. Run `sh extensions/text-friday/relay/install.sh`. It installs a LaunchAgent that keeps the relay running. The first reply asks for permission to control Messages: allow it.

The relay answers only one-to-one chats. It starts from the newest message, so texts sent before the first start are never answered. It keeps its state in `~/.friday-relay`: `links.json` (phone handle -> account and memory token), `state.json` (last message read) and `relay.log`.
