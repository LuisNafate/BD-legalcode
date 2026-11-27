"""Canonical checksums and cross-store reconciliation for the publisher/worker."""
import hashlib

from bson import json_util
from bson.json_util import CANONICAL_JSON_OPTIONS
from bson.binary import UuidRepresentation


def checksum(document):
    payload = {key: value for key, value in document.items() if key not in ("_id", "checksum")}
    options = CANONICAL_JSON_OPTIONS.with_options(uuid_representation=UuidRepresentation.STANDARD)
    encoded = json_util.dumps(payload, json_options=options,
                              sort_keys=True, separators=(",", ":"), ensure_ascii=False)
    return hashlib.sha256(encoded.encode("utf-8")).hexdigest()


def validate_semantics(document, collection):
    """Extra rules beyond JSON Schema. Call before inserting any publication."""
    if document["checksum"] != checksum(document):
        raise ValueError("Checksum mismatch")
    if collection == "exercise_versions":
        kind = document["type"]
        interaction, answer = document["interaction"], document["answer_spec"]
        if kind == "MULTIPLE_CHOICE":
            ids = [option["id"] for option in interaction["options"]]
            if len(set(ids)) != len(ids) or answer["option_id"] not in ids:
                raise ValueError("Invalid option IDs or correct answer")
        if kind == "MATCHING":
            left = [option["id"] for option in interaction["left"]]
            right = [option["id"] for option in interaction["right"]]
            pairs = answer["pairs"]
            if len(left) != len(set(left)) or len(right) != len(set(right)):
                raise ValueError("Duplicate matching IDs")
            if sorted(pair["left_id"] for pair in pairs) != sorted(left) or sorted(
                pair["right_id"] for pair in pairs
            ) != sorted(right):
                raise ValueError("Matching answer must be a complete bijection")
    if collection == "course_publications":
        grading = document["grading"]
        if grading["activities_weight"] + grading["exam_weight"] != 100:
            raise ValueError("Grading weights must sum to 100")
    if collection == "audit_template_versions":
        seen = {}
        for index, question in enumerate(document["questions"], start=1):
            options = {option["id"] for option in question["options"]}
            if question["id"] in seen or question["position"] != index or len(options) != len(question["options"]):
                raise ValueError("Invalid question order or duplicate IDs")
            for condition in question.get("show_if", []):
                if condition["option_id"] not in seen.get(condition["question_id"], set()):
                    raise ValueError("show_if must reference a preceding question option")
            seen[question["id"]] = options
        for suggestion in document.get("trait_suggestions", []):
            if suggestion["option_id"] not in seen.get(suggestion["question_id"], set()):
                raise ValueError("Trait suggestion references an unknown option")
    if collection == "audit_run_snapshots":
        summary = document["summary"]
        counts = {status: sum(finding["result_status"] == status for finding in document["findings"])
                  for status in ("COMPLIANT", "WARNING", "NON_COMPLIANT")}
        expected_status = "NON_COMPLIANT" if counts["NON_COMPLIANT"] else (
            "WARNING" if counts["WARNING"] else "COMPLIANT")
        total = sum(counts.values())
        if total == 0 or summary["global_status"] != expected_status:
            raise ValueError("Audit summary must reflect the worst finding")
        for status, field in (("COMPLIANT", "compliant_count"), ("WARNING", "warning_count"),
                              ("NON_COMPLIANT", "non_compliant_count")):
            if summary[field] != counts[status]:
                raise ValueError("Audit summary counts differ from findings")
        if abs(summary["compliance_score"] - round(100 * counts["COMPLIANT"] / total, 2)) > 0.005:
            raise ValueError("Audit summary score differs from findings")


def public_exercise(document):
    """Pre-answer projection. Feedback and answer_spec stay on the trusted server."""
    return {key: document[key] for key in (
        "exercise_uuid", "revision_uuid", "revision", "type", "prompt", "interaction", "legal_basis", "difficulty"
    )}


def reconcile(connection, mongo_database):
    """Return discrepancies, leaving data intact for an operator to resolve."""
    issues = []
    rows = connection.execute("""
        SELECT revision_uuid,mongo_collection,mongo_document_id,checksum
        FROM reconciliation_registry
    """).fetchall()
    known = set()
    for revision_uuid, collection, object_id, expected in rows:
        known.add((collection, revision_uuid))
        document = mongo_database[collection].find_one({"revision_uuid": revision_uuid})
        if document is None:
            issues.append({"revision_uuid": str(revision_uuid), "issue": "MISSING_DOCUMENT"})
            continue
        if str(document["_id"]) != object_id or document.get("checksum") != expected or checksum(document) != expected:
            issues.append({"revision_uuid": str(revision_uuid), "issue": "CHECKSUM_OR_ID_MISMATCH"})
        basis = connection.execute("""
            SELECT s.public_uuid,s.revision,b.is_primary FROM revision_legal_basis b
            JOIN legal_source s ON s.id=b.legal_source_id WHERE b.revision_uuid=%s
        """, (revision_uuid,)).fetchall()
        actual = {(str(item["source_uuid"]), item["revision"], item["is_primary"])
                  for item in document.get("legal_basis", [])}
        expected_basis = {(str(row[0]), row[1], row[2]) for row in basis}
        if expected_basis != actual:
            issues.append({"revision_uuid": str(revision_uuid), "issue": "LEGAL_BASIS_MISMATCH"})
    for collection in ("exercise_versions", "level_manifests", "course_publications",
                       "glossary_entry_versions", "audit_template_versions", "audit_run_snapshots"):
        for document in mongo_database[collection].find({"status": "PUBLISHED"}, {"revision_uuid": 1}):
            if (collection, document["revision_uuid"]) not in known:
                issues.append({"revision_uuid": str(document["revision_uuid"]), "issue": "ORPHAN_DOCUMENT"})
    return issues
