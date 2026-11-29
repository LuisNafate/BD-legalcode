BEGIN;

CREATE SEQUENCE certificate_folio_seq AS bigint MAXVALUE 999999999999;
SELECT setval(
    'certificate_folio_seq',
    coalesce(max(split_part(folio, '-', 3)::bigint), 1),
    count(*) > 0
)
FROM certificate;

COMMIT;
