# loomark

Reads and edits Markdown documents by scope, and keeps a folder of them the same
as the documents of a Loomark account.

## Usage

  loomark read [<file|folder|->] [--scope <id>]... [--format json|text]
  loomark edit <path|-> (--spec <file|-> | -j/--json <JSON>) [--dry-run] [--format json|text]
  loomark sync [<folder>]
  loomark sync --start <folder>
  loomark login [--server <origin>]
  loomark logout
  loomark whoami
  loomark --help | --version

## Documents

  read    Lists the scopes of a document. With --scope, shows those scopes and
          their content. --format text prints the content of one scope unchanged.
          For a folder, or without a path for the current one, lists its
          Markdown files. In a synced folder, state tells what the next sync does:
          new, changed and deleted are sent, synced is unchanged, ignored is left
          out, blocked cannot be read, recovery waits for you to merge it.
  edit    Applies one edit after checking that the document is the one you read.
          Reads the document, and prints the result, when the path is -.
          Any other editor works as well.
  sync    Makes the whole synced folder around the given or current folder the
          same as the account. Edits, new files and deletions go both ways.
          Run it before you read and after you edit.
          In a folder that is not synced yet, it only reports what would be sent.
          Show that to the person. Only if they agree, add --start.

  When a document changed on both sides, note.md gets the text of the cloud and
  note.recovery.md keeps yours. "changes" lists what you had changed. Merge them
  into note.md, delete note.recovery.md, then run sync again.

  Before sync deletes anything, it keeps a copy, whose path is in "deleted". To
  restore it, copy it back into the folder and run sync again.

  .loomarkignore in the folder keeps files out, one pattern a line:
  README.md, private/, **/draft-*.md. A synced document that is added stays as
  it is on both sides.

## Account

  login   Asks for a CLI token without showing it, or reads one line from standard
          input. Never pass the token as an argument.
  logout  Revokes that token on the server, then forgets it.
  whoami  Shows the account, what the token may do and until when, the synced
          folders, and how many of their files are not sent yet.

## Results

  Every command prints one JSON object, unless --format text asks for text.
  Only --help and --version always print text.

  exit 0  {"status":"ok", ...}
  exit 1  {"status":"failed","error":{"code":...,"retryable":...,"next":...}}
  exit 2  {"status":"attention","attention":[{"code":...,"next":...}], ...}

  With exit 2 the command did all it could, and the rest needs a decision. A
  failure also reports what was done before it, and looks the same with
  --format text. error.code names the reason, error.retryable tells whether the
  same command can succeed later, and error.next says what to do.

## Edit Spec Examples

  {"expected_hash":"<sha256>","scope":"<id>","content":"## Title\n\nBody"}
  {"expected_hash":"<sha256>","scope":"<id>","old":"before","new":"after"}
