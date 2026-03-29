#!/usr/bin/env bash
# Регистрирует шарды в кластере и наполняет somedb.helloDoc 1000 документами.
# configReplSet к этому моменту уже инициализирован (config-init).

set -euo pipefail

MONGOSH="mongosh --quiet --norc"

# ─────────────────────────────────────────────
# 1. Инициализация shard replica sets (1 primary + 2 secondary)
# ─────────────────────────────────────────────
echo "=== [1/4] Инициализация shard1ReplSet ==="

if $MONGOSH --host shard1-primary --port 27018 \
     --eval "rs.status().ok" 2>/dev/null | grep -q 1; then
  echo "[skip] shard1ReplSet уже инициализирован"
else
  $MONGOSH --host shard1-primary --port 27018 --eval '
    rs.initiate({
      _id: "shard1ReplSet",
      members: [
        { _id: 0, host: "shard1-primary:27018",    priority: 2 },
        { _id: 1, host: "shard1-secondary1:27018", priority: 1 },
        { _id: 2, host: "shard1-secondary2:27018", priority: 1 }
      ]
    })
  '
  echo "[ok] shard1ReplSet инициализирован"
fi

echo "=== [1/4] Инициализация shard2ReplSet ==="

if $MONGOSH --host shard2-primary --port 27018 \
     --eval "rs.status().ok" 2>/dev/null | grep -q 1; then
  echo "[skip] shard2ReplSet уже инициализирован"
else
  $MONGOSH --host shard2-primary --port 27018 --eval '
    rs.initiate({
      _id: "shard2ReplSet",
      members: [
        { _id: 0, host: "shard2-primary:27018",    priority: 2 },
        { _id: 1, host: "shard2-secondary1:27018", priority: 1 },
        { _id: 2, host: "shard2-secondary2:27018", priority: 1 }
      ]
    })
  '
  echo "[ok] shard2ReplSet инициализирован"
fi

echo "Ожидание PRIMARY на шардах (10 сек)..."
sleep 10

# ─────────────────────────────────────────────
# 2. Регистрация шардов
# ─────────────────────────────────────────────
echo ""
echo "=== [2/4] Регистрация шардов ==="

SHARDS_COUNT=$($MONGOSH --host mongos1 --port 27017 \
  --eval "db.getSiblingDB('config').shards.countDocuments({})" 2>/dev/null || echo "0")

if [ "${SHARDS_COUNT}" -ge 2 ]; then
  echo "[skip] Шарды уже зарегистрированы (${SHARDS_COUNT} шт.)"
else
  $MONGOSH --host mongos1 --port 27017 --eval '
    sh.addShard("shard1ReplSet/shard1-primary:27018,shard1-secondary1:27018,shard1-secondary2:27018");
    sh.addShard("shard2ReplSet/shard2-primary:27018,shard2-secondary1:27018,shard2-secondary2:27018");
  '
  echo "[ok] Оба шарда зарегистрированы"
fi

# ─────────────────────────────────────────────
# 3. Шардирование коллекции somedb.helloDoc
# ─────────────────────────────────────────────
echo ""
echo "=== [3/4] Шардирование somedb.helloDoc ==="

SHARDED=$($MONGOSH --host mongos1 --port 27017 \
  --eval "db.getSiblingDB('config').collections.countDocuments({_id:'somedb.helloDoc'})" \
  2>/dev/null || echo "0")

if [ "${SHARDED}" -ge 1 ]; then
  echo "[skip] somedb.helloDoc уже шардирована"
else
  $MONGOSH --host mongos1 --port 27017 --eval '
    sh.enableSharding("somedb");
    sh.shardCollection("somedb.helloDoc", { _id: "hashed" });
  '
  echo "[ok] somedb.helloDoc шардирована по hashed _id"
fi

# ─────────────────────────────────────────────
# 4. Seed: 1000 документов
# ─────────────────────────────────────────────
echo ""
echo "=== [4/4] Seed данные (1000 документов) ==="

DOC_COUNT=$($MONGOSH --host mongos1 --port 27017 \
  --eval "db.getSiblingDB('somedb').helloDoc.countDocuments({})" \
  2>/dev/null || echo "0")

if [ "${DOC_COUNT}" -ge 1000 ]; then
  echo "[skip] Данные уже есть (${DOC_COUNT} документов)"
else
  $MONGOSH --host mongos1 --port 27017 --eval '
    const db = db.getSiblingDB("somedb");
    const batch = [];
    for (var i = 0; i < 1000; i++) {
      batch.push({ age: i, name: "ly" + i });
    }
    const result = db.helloDoc.insertMany(batch, { ordered: false });
    print("Вставлено: " + result.insertedIds.length + " документов");
  '
  echo "[ok] 1000 документов вставлено в somedb.helloDoc"
fi

# ─────────────────────────────────────────────
# Итог
# ─────────────────────────────────────────────
echo ""
echo "============================================"
echo " Кластер готов!"
echo "============================================"

$MONGOSH --host mongos1 --port 27017 --eval '
  const count = db.getSiblingDB("somedb").helloDoc.countDocuments({});
  const shards = db.getSiblingDB("config").shards.countDocuments({});
  print("Шардов: " + shards);
  print("Документов в somedb.helloDoc: " + count);
'

echo " API: http://localhost:8080"