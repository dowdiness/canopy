# loomark

Headless Markdown scope reader and verified editor, and this device's
connection to a Loomark account.

## Usage

  loomark read <path|-> [--scope <id>]... [--format json|text]
  loomark edit <path|-> (--spec <file|-> | -j/--json <JSON>) [--dry-run] [--format json|text]
  loomark login [--server <origin>]
  loomark logout
  loomark whoami
  loomark --help | --version

## Documents

  read    Lists the scopes of a document. With --scope, shows those scopes and
          their content. --format text prints the content of one scope unchanged.
  edit    Applies one edit after checking that the document is the one you read.
          Reads the document, and prints the result, when the path is -.

## Account

  login   Asks for a CLI token without showing it, or reads one line from standard
          input. Never pass the token as an argument.
  logout  Revokes that token on the server, then forgets it.
  whoami  Shows the account, and what the token may do and until when.

## Results

  Every command prints one JSON object, unless --format text asks for text.
  Only --help and --version always print text.

  exit 0  {"status":"ok", ...}
  exit 1  {"status":"failed","error":{"code":...,"retryable":...,"next":...}}

  A failure looks the same with --format text. error.code names the reason,
  error.retryable tells whether the same command can succeed later, and
  error.next says what to do.

## Edit Spec Examples

  {"expected_hash":"<sha256>","scope":"<id>","content":"## Title\n\nBody"}
  {"expected_hash":"<sha256>","scope":"<id>","old":"before","new":"after"}
