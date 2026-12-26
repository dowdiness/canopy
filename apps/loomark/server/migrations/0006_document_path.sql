-- Where a document's file is in the synced folders, or NULL while no folder has
-- it. Every comparison ignores the case of ASCII letters, as the index does.
ALTER TABLE loomark_document ADD COLUMN path TEXT COLLATE NOCASE;

CREATE UNIQUE INDEX loomark_document_path ON loomark_document (owner, path)
WHERE path IS NOT NULL;
