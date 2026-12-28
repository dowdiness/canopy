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
          out, recovery waits for you to merge it, blocked cannot be synced for the
          given reason.
  edit    Applies one edit after checking that the document is the one you read.
          Reads the document, and prints the result, when the path is -.
          Any other editor works as well.
  sync    Makes the whole synced folder around the given or current folder the
          same as the account. Edits, new files, moves and deletions go both
          ways: to move or delete a document, move or delete its file. A document
          has the same path in every synced folder.
          Run it before you read and after you edit. When it ends with exit 0,
          both sides are the same and nothing is left to do.
          In a folder that is not synced yet, it only reports what would be sent.
          Show that to the person. Only if they agree, add --start.

  When a document changed on both sides, note.md gets the text of the cloud and
  note.recovery.md keeps yours. "changes" lists only what you had changed. Make
  those changes in note.md, delete note.recovery.md, then run sync again. Copying
  the whole recovery over note.md would undo the changes from the cloud.

  "deleted" lists what sync deleted, "in" the "cloud" or the "folder", and the
  path of a copy that stays on this device. To restore it, copy it back into the
  folder and run sync again.

  "moved" lists documents that got another path in the "cloud" or the "folder". If
  two devices moved a document, the one that synced first decides. A change of only
  upper and lower case is no move. Documents that no folder has named yet get their
  paths from the folder that syncs first: start with the one whose names you want.

  In a new folder, "same_path" lists files whose path a document of the account has
  already. Such a file becomes that document. If the texts differ, note.md gets the
  text of the cloud and note.recovery.md keeps yours.

  "path_taken" asks for another name for the file here, because another document of
  the account has its path. If the file is only a copy, delete it instead. "unsupported_name" means that no document can have the
  name of this file.

  .loomarkignore in the folder keeps files out, one pattern a line:
  README.md, private/, **/draft-*.md. A synced document that is added stays as
  it is on both sides.

## With Git

  loomark does not use git. If you keep the folder in git, let sync carry the
  files between devices, and leave .loomark.json out of the repository. When git
  brings the same files, the order matters:

  git pull, then sync          works.
  sync, commit, then git pull  works: git sees the same content on both sides.
  sync, then git pull          git refuses to overwrite files that are not committed.
                               Nothing is lost: commit, then pull.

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
