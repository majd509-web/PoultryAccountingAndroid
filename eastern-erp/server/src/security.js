export async function requireAuth(request, reply) {
  try { await request.jwtVerify(); }
  catch { return reply.code(401).send({ error: "UNAUTHENTICATED", message: "يلزم تسجيل الدخول" }); }
}
export function requirePermission(code) {
  return async function(request, reply) {
    const { rows } = await request.server.pg.query(`
      SELECT 1
      FROM users u
      JOIN user_roles ur ON ur.user_id=u.id
      JOIN role_permissions rp ON rp.role_id=ur.role_id
      JOIN permissions p ON p.id=rp.permission_id
      WHERE u.id=$1 AND u.is_active=true AND p.permission_code=$2
      LIMIT 1
    `, [request.user.sub, code]);
    if (!rows.length) return reply.code(403).send({ error: "FORBIDDEN", message: "لا تملك صلاحية تنفيذ هذه العملية" });
  };
}
export function audit(request, client, action, entityType, entityId, afterData={}) {
  return client.query(
    "INSERT INTO audit_log(user_id,action,entity_type,entity_id,after_data) VALUES($1,$2,$3,$4,$5)",
    [request.user.sub, action, entityType, entityId, JSON.stringify(afterData)]
  );
}