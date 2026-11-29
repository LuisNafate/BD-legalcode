BEGIN;

ALTER TABLE privacy_request ADD COLUMN request_detail varchar(2000) NOT NULL DEFAULT '';
CREATE SEQUENCE privacy_folio_seq AS bigint MAXVALUE 9999999999;
SELECT setval(
    'privacy_folio_seq',
    coalesce(max(split_part(folio, '-', 3)::bigint), 1),
    count(*) > 0
)
FROM privacy_request;

COMMIT;
