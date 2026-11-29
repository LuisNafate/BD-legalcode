"""Install strict MongoDB 8 validators and indexes. Requires pymongo."""
import argparse
import os

from pymongo import MongoClient


def obj(properties, required=None):
    schema = {
        "bsonType": "object",
        "additionalProperties": False,
        "properties": properties,
    }
    required_fields = list(properties) if required is None else required
    if required_fields:
        schema["required"] = required_fields
    return schema


def array(items, minimum=0, maximum=200, unique=False):
    return {"bsonType": "array", "items": items, "minItems": minimum,
            "maxItems": maximum, "uniqueItems": unique}


UUID = {"bsonType": "binData"}
TEXT = {"bsonType": "string", "minLength": 1}
DATE = {"bsonType": "date"}
INT = {"bsonType": "int", "minimum": 1}
HASH = {"bsonType": "string", "pattern": "^[0-9a-f]{64}$"}
STATUS = {"enum": ["DRAFT", "PUBLISHED", "ARCHIVED"]}
RESULT = {"enum": ["COMPLIANT", "WARNING", "NON_COMPLIANT"]}
PROJECT_TYPE = {"enum": ["WEB", "MOBILE", "BACKEND", "DATABASE"]}
BASIS = array(obj({"source_uuid": UUID, "revision": INT, "is_primary": {"bsonType": "bool"}}), 1, 10, True)
OPTION = obj({"id": TEXT, "text": TEXT})
COMMON = {
    "_id": {"bsonType": "objectId"}, "revision_uuid": UUID, "revision": INT,
    "schema_version": INT, "checksum": HASH, "status": STATUS,
    "created_at": DATE, "published_at": DATE,
}


def versioned(properties, required, **extra):
    fields = {**COMMON, **properties}
    schema = obj(fields, ["revision_uuid", "revision", "schema_version", "checksum", "status",
                          "created_at", *required])
    schema["allOf"] = [{"oneOf": [
        {"properties": {"status": {"enum": ["DRAFT", "ARCHIVED"]}}},
        {"properties": {"status": {"enum": ["PUBLISHED"]}}, "required": ["published_at"]},
    ]}]
    schema.update(extra)
    return schema


EXERCISE = versioned({
    "exercise_uuid": UUID, "course_uuid": UUID, "level_uuid": UUID,
    "type": {"enum": ["MULTIPLE_CHOICE", "TRUE_FALSE", "FILL_BLANK", "MATCHING"]},
    "prompt": TEXT, "interaction": {"bsonType": "object"}, "answer_spec": {"bsonType": "object"},
    "feedback": obj({"correct": TEXT, "incorrect": TEXT}),
    "legal_basis": BASIS, "difficulty": {"enum": ["BASIC", "INTERMEDIATE", "ADVANCED"]},
}, ["exercise_uuid", "course_uuid", "type", "prompt", "interaction", "answer_spec",
    "feedback", "legal_basis", "difficulty"], oneOf=[
    {"properties": {
        "type": {"enum": ["MULTIPLE_CHOICE"]},
        "interaction": obj({"options": array(OPTION, 2, 8, True)}),
        "answer_spec": obj({"option_id": TEXT}),
    }},
    {"properties": {
        "type": {"enum": ["TRUE_FALSE"]}, "interaction": obj({}),
        "answer_spec": obj({"value": {"bsonType": "bool"}}),
    }},
    {"properties": {
        "type": {"enum": ["FILL_BLANK"]}, "interaction": obj({"template": TEXT}),
        "answer_spec": obj({"accepted": array(TEXT, 1, 10, True),
                            "case_sensitive": {"bsonType": "bool"}, "accent_sensitive": {"bsonType": "bool"}}),
    }},
    {"properties": {
        "type": {"enum": ["MATCHING"]},
        "interaction": obj({"left": array(OPTION, 2, 12, True), "right": array(OPTION, 2, 12, True)}),
        "answer_spec": obj({"pairs": array(obj({"left_id": TEXT, "right_id": TEXT}), 2, 12, True)}),
    }},
])

MANIFEST = versioned({
    "manifest_uuid": UUID, "course_uuid": UUID, "level_uuid": UUID,
    "course_version": INT, "level_revision": INT,
    "exercise_revisions": array(UUID, 10, 10, True),
    "intro_blocks": array(obj({"type": {"enum": ["TEXT", "TERM"]}, "text": TEXT}), 0, 30),
    "published_by": UUID,
}, ["manifest_uuid", "course_uuid", "level_uuid", "course_version", "level_revision",
    "exercise_revisions", "intro_blocks", "published_by"])

PUBLICATION = versioned({
    "publication_uuid": UUID, "course_uuid": UUID, "course_version": INT,
    "level_manifest_uuids": array(UUID, 1, 500, True),
    "glossary_revision_uuids": array(UUID, 0, 1000, True),
    "mastery_pool": array(UUID, 40, 10000, True),
    "grading": obj({
        "activities_weight": {"bsonType": ["int", "double"], "minimum": 0, "maximum": 100},
        "exam_weight": {"bsonType": ["int", "double"], "minimum": 0, "maximum": 100},
        "mastery_size": {"enum": [20]},
    }),
}, ["publication_uuid", "course_uuid", "course_version", "level_manifest_uuids",
    "glossary_revision_uuids", "mastery_pool", "grading"])

GLOSSARY = versioned({
    "entry_uuid": UUID, "course_uuid": UUID, "term": TEXT,
    "synonyms": array(TEXT, 0, 20, True), "abbreviation": TEXT,
    "definition": {"bsonType": "string", "minLength": 1, "maxLength": 4000},
    "legal_basis": BASIS,
}, ["entry_uuid", "term", "synonyms", "definition", "legal_basis"])

AUDIT_OPTION = obj({"id": TEXT, "text": TEXT, "result_status": RESULT,
                    "observation": TEXT, "recommendation": TEXT, "legal_basis": BASIS})
QUESTION = obj({
    "id": TEXT, "position": INT, "text": TEXT, "options": array(AUDIT_OPTION, 2, 8),
    "show_if": array(obj({"question_id": TEXT, "option_id": TEXT}), 0, 100),
}, ["id", "position", "text", "options"])
TEMPLATE = versioned({
    "template_uuid": UUID, "version": INT, "project_type": PROJECT_TYPE,
    "questions": array(QUESTION, 1, 200), "legal_basis": BASIS,
    "trait_suggestions": array(obj({"trait_code": TEXT, "question_id": TEXT, "option_id": TEXT}), 0, 200),
    "effective_from": DATE, "effective_to": DATE,
}, ["template_uuid", "version", "project_type", "questions", "legal_basis", "effective_from"])

SNAPSHOT = versioned({
    "run_uuid": UUID, "project_uuid": UUID, "owner_user_uuid": UUID,
    "template_uuid": UUID, "template_version": INT,
    "project_snapshot": obj({"name": TEXT, "project_type": PROJECT_TYPE, "description": {"bsonType": "string"}}),
    "readme_evidence": obj({"sha256": HASH, "extractor_version": TEXT,
        "signals": array({"enum": ["LICENSE_SECTION", "PRIVACY_SECTION", "SECURITY_SECTION",
                                    "HTTPS_LINK"]}, 0, 4, True)}),
    "answers": array(obj({"question_id": TEXT, "option_id": TEXT,
        "origin": {"enum": ["MANUAL", "SUGGESTION_ACCEPTED", "SUGGESTION_CHANGED"]},
        "suggested_option_id": TEXT}, ["question_id", "option_id", "origin"]), 1, 200),
    "findings": array(obj({"question_id": TEXT, "result_status": RESULT, "observation": TEXT,
                           "recommendation": TEXT, "legal_basis": BASIS}), 1, 200),
    "summary": obj({"global_status": RESULT,
        "compliant_count": {"bsonType": "int", "minimum": 0},
        "warning_count": {"bsonType": "int", "minimum": 0},
        "non_compliant_count": {"bsonType": "int", "minimum": 0},
        "compliance_score": {"bsonType": ["int", "double"], "minimum": 0, "maximum": 100},
        "extractor_version": TEXT}, ["global_status", "compliant_count", "warning_count",
                                     "non_compliant_count", "compliance_score"]),
    "completed_at": DATE,
}, ["run_uuid", "project_uuid", "owner_user_uuid", "template_uuid", "template_version",
    "project_snapshot", "answers", "findings", "summary", "completed_at"])

PROCESSED = obj({
    "_id": {"bsonType": "objectId"}, "event_uuid": UUID, "event_type": TEXT,
    "processed_at": DATE, "result_checksum": HASH, "expires_at": DATE,
}, ["event_uuid", "event_type", "processed_at", "expires_at"])

SCHEMAS = {
    "exercise_versions": EXERCISE, "level_manifests": MANIFEST,
    "course_publications": PUBLICATION, "glossary_entry_versions": GLOSSARY,
    "audit_template_versions": TEMPLATE, "audit_run_snapshots": SNAPSHOT, "processed_events": PROCESSED,
}
IDENTITIES = {
    "exercise_versions": ("exercise_uuid", "revision"),
    "level_manifests": ("manifest_uuid",),
    "course_publications": ("course_uuid", "course_version"),
    "glossary_entry_versions": ("entry_uuid", "revision"),
    "audit_template_versions": ("template_uuid", "version"),
    "audit_run_snapshots": ("run_uuid",),
    "processed_events": ("event_uuid",),
}


def install(database):
    for name, schema in SCHEMAS.items():
        validator = {"$jsonSchema": schema}
        if name in database.list_collection_names():
            database.command("collMod", name, validator=validator,
                             validationLevel="strict", validationAction="error")
        else:
            database.create_collection(name, validator=validator,
                                       validationLevel="strict", validationAction="error")
        collection = database[name]
        collection.create_index([(field, 1) for field in IDENTITIES[name]], unique=True)
        if name != "processed_events":
            collection.create_index("revision_uuid", unique=True)
            collection.create_index([("status", 1), ("published_at", -1)])
    database.course_publications.create_index("publication_uuid", unique=True)
    database.exercise_versions.create_index([("level_uuid", 1), ("status", 1), ("revision", -1)])
    database.glossary_entry_versions.create_index([("term", "text"), ("synonyms", "text")], default_language="spanish")
    database.glossary_entry_versions.create_index([("course_uuid", 1), ("status", 1)])
    database.audit_template_versions.create_index([("project_type", 1), ("status", 1)])
    database.audit_run_snapshots.create_index("owner_user_uuid")
    database.processed_events.create_index("expires_at", expireAfterSeconds=0)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--database", default="legalcode")
    options = parser.parse_args()
    with MongoClient(os.environ["MONGO_URI"], uuidRepresentation="standard") as client:
        install(client[options.database])
        print("Installed 7 strict validators and indexes")
