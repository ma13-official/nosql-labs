// Часть 2. Ролевая модель MongoDB.
// Запускается от администратора: mongosh "$MONGO_URI" --file roles.js
// Скрипт идемпотентен: пересоздаёт учебных пользователей и роли.

const admin = db.getSiblingDB("admin");
const shop = db.getSiblingDB("study_shop");
const logs = db.getSiblingDB("study_logs");

const PASSWORD = (name) => `${name.charAt(0).toUpperCase()}${name.slice(1)}2026`;

function dropUserIfExists(name) {
  if (admin.getUser(name)) admin.dropUser(name);
}

function ensureRole(name, privileges, inheritedRoles = []) {
  if (admin.getRole(name)) admin.dropRole(name);
  admin.createRole({ role: name, privileges, roles: inheritedRoles });
  print(`role ensured: ${name}`);
}

function ensureUser(name, password, roles) {
  dropUserIfExists(name);
  admin.createUser({ user: name, pwd: password, roles });
  print(`user ensured: ${name}`);
}

print("== очистка предыдущих учебных объектов ==");
["shop_reader", "shop_writer", "support_agent", "orders_reader", "log_ingest", "temp_analyst"]
  .forEach(dropUserIfExists);
if (admin.getUser("exporter")) {
  admin.revokeRolesFromUser("exporter", [{ role: "metrics_reader", db: "admin" }]);
}
["orders_only", "shop_support", "logs_writer", "temp_read_all"]
  .forEach((name) => admin.getRole(name) && admin.dropRole(name));

print("\n== создание собственных ролей ==");
ensureRole("orders_only", [
  { resource: { db: "study_shop", collection: "orders" }, actions: ["find"] },
]);

ensureRole("shop_support", [
  { resource: { db: "study_shop", collection: "tickets" }, actions: ["find", "update"] },
  { resource: { db: "study_shop", collection: "orders" }, actions: ["find"] },
]);

ensureRole("logs_writer", [
  { resource: { db: "study_logs", collection: "events" }, actions: ["insert"] },
]);

// Кастомная роль мониторинга: минимум прав, необходимый экспортёру метрик.
ensureRole("metrics_reader", [], [{ role: "clusterMonitor", db: "admin" }]);

ensureRole("temp_read_all", [
  { resource: { db: "study_shop", collection: "" }, actions: ["find"] },
]);

print("\n== создание пользователей и назначение ролей ==");
ensureUser("shop_reader", PASSWORD("shop_reader"), [{ role: "read", db: "study_shop" }]);
ensureUser("shop_writer", PASSWORD("shop_writer"), [{ role: "readWrite", db: "study_shop" }]);
ensureUser("support_agent", PASSWORD("support_agent"), [{ role: "shop_support", db: "admin" }]);
ensureUser("orders_reader", PASSWORD("orders_reader"), [{ role: "orders_only", db: "admin" }]);
ensureUser("log_ingest", PASSWORD("log_ingest"), [{ role: "logs_writer", db: "admin" }]);
ensureUser("temp_analyst", PASSWORD("temp_analyst"), [{ role: "temp_read_all", db: "admin" }]);

// Если экспортёр уже создан (повторный прогон), возвращаем ему роль мониторинга.
if (admin.getUser("exporter")) {
  admin.grantRolesToUser("exporter", [{ role: "metrics_reader", db: "admin" }]);
}

print("\n== выдача и отзыв роли ==");
admin.grantRolesToUser("shop_reader", [{ role: "orders_only", db: "admin" }]);
print("granted orders_only -> shop_reader");
printjson(admin.getUser("shop_reader", { showPrivileges: false }).roles.map((r) => r.role).sort());

admin.revokeRolesFromUser("shop_reader", [{ role: "orders_only", db: "admin" }]);
print("revoked orders_only <- shop_reader");
printjson(admin.getUser("shop_reader", { showPrivileges: false }).roles.map((r) => r.role).sort());

print("\n== изменение набора операций у существующей роли shop_support ==");
const supportBefore = admin.getRole("shop_support", { showPrivileges: true });
printjson(supportBefore.privileges);

admin.updateRole("shop_support", {
  privileges: [
    { resource: { db: "study_shop", collection: "tickets" }, actions: ["find", "update", "insert"] },
    { resource: { db: "study_shop", collection: "orders" }, actions: ["find"] },
  ],
});
print("shop_support: добавлено действие insert на study_shop.tickets");
printjson(admin.getRole("shop_support", { showPrivileges: true }).privileges);

print("\n== удаление временной роли и пользователя ==");
admin.dropUser("temp_analyst");
admin.dropRole("temp_read_all");
print(`user temp_analyst exists: ${admin.getUser("temp_analyst") !== null}`);
print(`role temp_read_all exists: ${admin.getRole("temp_read_all") !== null}`);

print("\n== итоговое состояние ==");
printjson(admin.getUsers().users.map((u) => ({
  user: u.user,
  roles: u.roles.map((r) => `${r.role}@${r.db}`).sort(),
})));

printjson(admin.getRoles({ showBuiltinRoles: false, showPrivileges: true }).roles.map((r) => ({
  role: r.role,
  privileges: r.privileges,
  inherited: r.roles.map((x) => `${x.role}@${x.db}`),
})));
