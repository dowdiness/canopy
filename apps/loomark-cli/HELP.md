# loomark

Headless Markdown scope reader and verified editor.

## Usage

  loomark read <path|-> [--scope <id>]... [--raw | --format json|text]
  loomark edit <path|-> (--spec <file|-> | -j/--json <JSON>) [--dry-run] [--format json|text]
  loomark --help | --version

## Exit Codes

  0  Success (JSONL or text on stdout)
  1  Usage, JSON spec, or I/O error (message on stderr)
  2  Semantic refusal (structured JSON on stdout)

## Edit Spec Examples

  {"expected_hash":"<sha256>","scope":"<id>","content":"## Title\n\nBody"}
  {"expected_hash":"<sha256>","scope":"<id>","old":"before","new":"after"}
