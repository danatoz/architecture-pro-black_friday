# Горячие шарды MongoDB: как жить дальше

## Проблема

70% запросов — категория «Электроника». Один шард умирает, остальные скучают.

---

## Метрики (смотреть в первую очередь)

| Что | Warning | Critical |
|-----|---------|----------|
| Ops/s на шард | >1.5x от среднего | >2x |
| CPU | >70% | >90% |
| Дисбаланс чанков | >30% | >50% |
| Jumbo chunks | >5 | >20 |
| Запросы к electronics | >50% | >70% |

Остальное — по ситуации.

---

## Скрипты (копировать и запускать)

### Проверка баланса

```javascript
function checkChunkBalance(dbName) {
  const results = {};
  db.getSiblingDB(dbName).getCollectionNames().forEach(collName => {
    const stats = db.getSiblingDB(dbName).runCommand({ collStats: collName, scale: 1 });
    if (stats.sharded) {
      const chunks = db.getSiblingDB("config").chunks.aggregate([
        { $match: { ns: `${dbName}.${collName}` } },
        { $group: { _id: "$shard", chunkCount: { $sum: 1 } } }
      ]).toArray();
      const avg = chunks.reduce((s,c) => s + c.chunkCount, 0) / chunks.length;
      results[collName] = chunks.map(c => ({
        shard: c._id,
        chunks: c.chunkCount,
        deviation: ((c.chunkCount - avg) / avg * 100).toFixed(2) + '%'
      }));
    }
  });
  return results;
}
// checkChunkBalance("mobile_world")
```

### Анализ нагрузки

```javascript
function analyzeShardLoad() {
  const shards = db.adminCommand({ listShards: 1 }).shards;
  const stats = shards.map(shard => {
    const host = shard.host.split('/')[1] || shard.host;
    const s = new Mongo(host).getDB("admin").serverStatus();
    return {
      shard: shard._id,
      ops: s.opcounters.query + s.opcounters.update + s.opcounters.insert,
      cpu: s.cpu.process.user + s.cpu.process.system
    };
  });
  const avg = stats.reduce((s,x) => s + x.ops, 0) / stats.length;
  return {
    stats,
    hotShards: stats.filter(x => x.ops > avg * 1.5),
    imbalanceRatio: (Math.max(...stats.map(x => x.ops)) / avg).toFixed(2)
  };
}
// analyzeShardLoad()
```

### Профилирование

```javascript
use mobile_world
db.setProfilingLevel(1, 100);
// Топ-5 медленных:
db.system.profile.find({ ns: "mobile_world.products", ts: { $gte: new Date(Date.now() - 3600000) } })
  .sort({ millis: -1 }).limit(5).toArray();
```

---

## Балансировщик (базовая настройка)

```javascript
sh.startBalancer();  // если выключен

use config
db.settings.updateOne({ _id: "balancer" }, { $set: { 
  stoppingThreshold: 1.2,  // порог 20%
  chunkSize: 64 
}}, { upsert: true });

// Запускать ночью
db.settings.updateOne({ _id: "activeWindow" }, { $set: { 
  activeWindow: { start: "02:00", stop: "06:00" } 
}}, { upsert: true });
```

---

## Стратегии (от простого к сложному)

### 1. Pre-splitting (до начала нагрузки)

```javascript
db.adminCommand({ enableSharding: "mobile_world" });
db.adminCommand({
  shardCollection: "mobile_world.products",
  key: { _id: "hashed" },
  numInitialChunks: 20
});
```

### 2. Ручная миграция (когда уже горит)

```javascript
function rebalanceHotChunks(dbName, collName, from, to, count) {
  const chunks = db.getSiblingDB("config").chunks.find({
    ns: `${dbName}.${collName}`, shard: from
  }).sort({ min: 1 }).limit(count).toArray();
  
  chunks.forEach(chunk => {
    db.adminCommand({ moveChunk: `${dbName}.${collName}`, find: chunk.min, to });
  });
}
// rebalanceHotChunks("mobile_world", "products", "shard01", "shard03", 5)
```

### 3. Выделенный шард для электроники

```javascript
db.adminCommand({ addShardToZone: "shard04", zone: "electronics_zone" });
db.adminCommand({
  updateZoneKeyRange: "mobile_world.products",
  min: { category: "electronics", _id: MinKey },
  max: { category: "electronics", _id: MaxKey },
  zone: "electronics_zone"
});
```

### 4. Read Preferences (разделить чтение/запись)

```javascript
// Запись
const writeClient = new MongoClient(uri, { readPreference: 'primary' });

// Отчёты — с secondary
const analyticsClient = new MongoClient(uri, { readPreference: 'secondaryPreferred' });

// Каталог — с nearest
const catalogClient = new MongoClient(uri, { readPreference: 'nearest' });
```

### 5. Составной ключ (если категория — боль)

```javascript
db.adminCommand({
  shardCollection: "mobile_world.products",
  key: { category: 1, _id: "hashed" }
});
```

---

## Авто-ребаланс (запускать по крону)

```javascript
function autoRebalance() {
  const { stats, hotShards, imbalanceRatio } = analyzeShardLoad();
  if (imbalanceRatio < 1.5) return;
  
  const coldShard = stats.sort((a,b) => a.ops - b.ops)[0];
  
  hotShards.forEach(hot => {
    ["mobile_world.products", "mobile_world.orders"].forEach(coll => {
      rebalanceHotChunks(coll.split('.')[0], coll.split('.')[1], hot.shard, coldShard.shard, 3);
    });
  });
}
// setInterval(autoRebalance, 300000); // каждые 5 минут
```

---

## Рекомендации (чтобы не повторилось)

| Сценарий | Шард-ключ | Не брать |
|----------|-----------|----------|
| Запросы по категории | `{category: 1, _id: "hashed"}` | `category` |
| Равномерная запись | `{_id: "hashed"}` | `{created_at: 1}` |
| Запросы по юзеру | `{user_id: "hashed"}` | `user_id` |

**Для электроники:**
- Выделенный шард с ресурсами
- Кэш на Redis (топ-100 товаров)
- Чтение с secondary

---

## Prometheus (если вдруг нужно)

```yaml
# prometheus.yml
scrape_configs:
  - job_name: 'mongodb-shards'
    static_configs:
      - targets: ['shard01:27017', 'shard02:27017', 'shard03:27017']

# alerting_rules.yml
groups:
  - name: mongodb_alerts
    rules:
      - alert: HotShard
        expr: (rate(mongodb_ss_opcounters_query[5m]) / avg(rate(mongodb_ss_opcounters_query[5m]))) > 1.5
        for: 5m
        labels: { severity: warning }
        
      - alert: ChunkImbalance
        expr: (mongodb_mongos_db_collection_chunks / avg(mongodb_mongos_db_collection_chunks)) > 1.3
        for: 10m
```

---

## План действий (когда всё горит)

**1. Диагностика (5 минут)**
```javascript
sh.status();
db.adminCommand({ top: 1 });
```

**2. Быстро потушить**
```javascript
sh.startBalancer();
db.adminCommand({ balancerStart: 1 });
db.adminCommand({ moveChunk: "mobile_world.products", find: { _id: ObjectId("...") }, to: "shard03" });
```

**3. Потом разобраться**
- Добавить шарды
- Пересмотреть ключ
- Внедрить кэш

---

## Таблица (шпаргалка)

| Метрика | Порог | Что делать |
|---------|-------|------------|
| Ops/s > 1.5x | Warning | Проверить чанки |
| Ops/s > 2x | Critical | Мигрировать вручную |
| Дисбаланс > 30% | Warning | Настроить балансировщик |
| Дисбаланс > 50% | Critical | Принудительная балансировка |
| CPU > 90% | Critical | Добавить шард |
| Electronics > 70% | Warning | Выделенный шард |

---

Диаграмма — в `docs/diagrams/task-8-1.drawio`.
