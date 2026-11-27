// Execute in mongosh against the LegalCode database as an administrator.
// Credentials are provisioned through the deployment secret manager.
const names = [
  "exercise_versions", "level_manifests", "course_publications",
  "glossary_entry_versions", "audit_template_versions", "audit_run_snapshots"
];
const privileges = names.map(name => ({
  resource: { db: db.getName(), collection: name },
  actions: ["find", "insert"]
}));
privileges.push({
  resource: { db: db.getName(), collection: "processed_events" },
  actions: ["find", "insert"]
});
const definition = { privileges, roles: [] };
if (db.getRole("legalcode_publisher")) {
  db.updateRole("legalcode_publisher", definition);
} else {
  db.createRole({ role: "legalcode_publisher", ...definition });
}
// Assign a separate maintenance role for authorized snapshot removal during ARCO.
// Published revisions are inserted anew, with updates/deletes reserved for maintenance.
