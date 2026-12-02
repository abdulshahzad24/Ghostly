# Ghostly privacy and security

Ghostly has no analytics or servers of its own. Builds with email sign-in ask for an account before an agent can be connected.

**Stored on your Mac (not encrypted beyond FileVault):** moodboards, ask history and captures in
`~/Library/Application Support/Ghostly`; clipboard history in `…/ClipShelf`; shelved files in `…/DropHop`.
Copies marked secret or transient by password managers are not recorded.

**Leaves your Mac only when you ask:**
- Select & ask with your own agent runs your installed Claude Code or Codex CLI, which sends the selection and
  question to its provider under your own sign-in. Ghostly stores no keys or tokens. The default is on-device.
- A custom CLI receives the selection and question too. Ghostly cannot limit what that command does with them.
- Builds with email sign-in enabled send your email address and code to Supabase (the code email is delivered by
  Brevo). Ghostly keeps only your email address on this Mac.
- DropHop "make a link" uploads the file to a public third-party host, after a confirmation. Anyone with the link can download it.

**Permissions:** Screen Recording (select, grab, colour peek), Desktop/Documents/Downloads (screenshot history).
