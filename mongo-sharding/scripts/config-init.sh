#!/usr/bin/env bash
# Инициализирует configReplSet.
# Запускается ДО старта mongos — это критично.

set -euo pipefail

MONGOSH="mongosh --quiet --norc"

echo "=== Инициализация configReplSet ==="

# Проверяем — вдруг уже инициализирован (повторный запуск)
if $MONGOSH --host configsvr1 --port 27019 \
     --eval "rs.status().ok" 2>/dev/null | grep -q 1; then
  echo "[skip] configReplSet уже инициализирован"
  exit 0
fi

$MONGOSH --host configsvr1 --port 27019 --eval '
  rs.initiate({
    _id: "configReplSet",
    configsvr: true,
    members: [
      { _id: 0, host: "configsvr1:27019" },
      { _id: 1, host: "configsvr2:27019" }
    ]
  })
'

# Ждём, пока PRIMARY выберется
echo "Ожидание PRIMARY configReplSet..."
until $MONGOSH --host configsvr1 --port 27019 \
       --eval "rs.isMaster().ismaster" 2>/dev/null | grep -q true; do
  sleep 2
done

echo "[ok] configReplSet готов, PRIMARY выбран"