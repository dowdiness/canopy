# loomark

Headless Markdown scope reader and verified editor, and this device's
connection to a Loomark account.

## Usage

  loomark read <path|-> [--scope <id>]... [--raw | --format json|text]
  loomark edit <path|-> (--spec <file|-> | -j/--json <JSON>) [--dry-run] [--format json|text]
  loomark login [--server <origin>]
  loomark logout
  loomark whoami
  loomark --help | --version

## Account

  login   Asks for a CLI token without showing it, or reads one line from standard
          input. Never pass the token as an argument.
  logout  Revokes that token on the server, then forgets it.
  whoami  Shows the account, and what the token may do and until when.

  Each prints one JSON object. When it fails, error.code names the reason,
  error.retryable tells whether trying again can help, and error.next says what
  to do. Mistyped arguments are a message on stderr, as for every command.

## Exit Codes

  0  Success (JSONL or text on stdout)
  1  Usage, JSON spec, or I/O error (message on stderr), or an account command
     that failed (JSON on stdout)
  2  Semantic refusal (structured JSON on stdout)

## Edit Spec Examples

  {"expected_hash":"<sha256>","scope":"<id>","content":"## Title\n\nBody"}
  {"expected_hash":"<sha256>","scope":"<id>","old":"before","new":"after"}
