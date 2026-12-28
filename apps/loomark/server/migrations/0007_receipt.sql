-- An operation ID stands for one change, so the receipt needs no hash of it.
ALTER TABLE loomark_receipt DROP COLUMN request_hash;
