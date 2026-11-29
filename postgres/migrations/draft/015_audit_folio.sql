BEGIN;

CREATE SEQUENCE audit_folio_seq AS bigint MAXVALUE 99999999999;
SELECT setval(
    'audit_folio_seq',
    coalesce(max(split_part(rcn_folio, '-', 3)::bigint), 1),
    count(rcn_folio) > 0
)
FROM audit_run;

COMMIT;
