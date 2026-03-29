# Архитектурный документ: MongoDB и Cassandra для онлайн-магазина «Мобильный мир»

**Версия:** 1.0  
**Дата:** 29 марта 2026

---

## Содержание

1. [Задание 7: Стратегии шардирования MongoDB](#задание-7-стратегии-шардирования-mongodb)
2. [Задание 8: Выявление и устранение горячих шардов](#задание-8-выявление-и-устранение-горячих-шардов)
3. [Задание 9: Read Preferences и консистентность](#задание-9-read-preferences-и-консистентность)
4. [Задание 10: Миграция на Cassandra](#задание-10-миграция-на-cassandra)

---

## Задание 7: Стратегии шардирования MongoDB

### 7.1. Коллекция `orders` (Заказы)

#### Схема коллекции

```json
{
  "_id": "ObjectId",
  "customer_id": "ObjectId",
  "order_date": "Date",
  "items": [
    {
      "product_id": "ObjectId",
      "name": "String",
      "quantity": "Int32",
      "price": "Double"
    }
  ],
  "status": "String (pending|confirmed|processing|shipped|delivered|cancelled)",
  "total_amount": "Double",
  "geo_zone": "String"
}
```

#### Шард-ключ: `{customer_id: "hashed"}`

**Обоснование:**
- Запросы истории заказов идут по `customer_id`
- Hashed распределение предотвращает горячие точки от VIP-клиентов
- Все заказы пользователя на одном шарде → нет scatter-gather

**Команды настройки:**
```javascript
use mobile_world
db.adminCommand({ enableSharding: "mobile_world" })
db.orders.createIndex({ customer_id: "hashed" })
db.adminCommand({
  shardCollection: "mobile_world.orders",
  key: { customer_id: "hashed" }
})
```

**Вторичные индексы:**
```javascript
db.orders.createIndex({ customer_id: 1, status: 1 })
db.orders.createIndex({ order_date: -1 })
db.orders.createIndex({ geo_zone: 1, order_date: -1 })
```

---

### 7.2. Коллекция `products` (Товары)

#### Схема коллекции

```json
{
  "_id": "ObjectId",
  "name": "String",
  "category": "String",
  "price": "Double",
  "stock_by_zone": {
    "moscow": "Int32",
    "spb": "Int32",
    "ekb": "Int32",
    "kaliningrad": "Int32"
  },
  "attributes": "Object",
  "description": "String"
}
```

#### Шард-ключ: `{_id: "hashed"}`

**Обоснование:**
- Частые обновления остатков → равномерная запись
- Защита от горячих точек при флэш-сейлах
- Поиск по `_id` идёт напрямую к шарду

**Команды настройки:**
```javascript
db.products.createIndex({ _id: "hashed" })
db.adminCommand({
  shardCollection: "mobile_world.products",
  key: { _id: "hashed" }
})
```

**Альтернатива для больших каталогов:**
```javascript
// Составной ключ: category + hashed _id
db.adminCommand({
  shardCollection: "mobile_world.products",
  key: { category: 1, _id: "hashed" }
})
```

---

### 7.3. Коллекция `carts` (Корзины)

#### Схема коллекции

```json
{
  "_id": "ObjectId",
  "shard_key": "String",  // user_id или session_id
  "user_id": "ObjectId (opt)",
  "session_id": "String (opt)",
  "items": [
    {
      "product_id": "ObjectId",
      "quantity": "Int32",
      "added_at": "Date"
    }
  ],
  "status": "String (active|ordered|abandoned)",
  "created_at": "Date",
  "updated_at": "Date",
  "expires_at": "Date (TTL)"
}
```

#### Шард-ключ: `{shard_key: "hashed"}`

**Обоснование:**
- Унифицированный доступ по `user_id` или `session_id`
- Все операции с корзиной на одном шарде
- Эффективное слияние гостевой корзины в пользовательскую

**Команды настройки:**
```javascript
db.carts.createIndex({ shard_key: "hashed" })
db.carts.createIndex({ expires_at: 1 }, { expireAfterSeconds: 0 })
db.adminCommand({
  shardCollection: "mobile_world.carts",
  key: { shard_key: "hashed" }
})
```

---

### 7.4. Сводная таблица

| Коллекция | Шард-ключ | Тип | Преимущества | Риски |
|-----------|-----------|-----|--------------|-------|
| `orders` | `customer_id` | Hashed | Запросы по пользователю локализованы | Горячие точки у VIP-клиентов ( mitigated hash) |
| `products` | `_id` | Hashed | Равномерная запись, защита от hot spots | Запросы по категории требуют scatter-gather |
| `carts` | `shard_key` | Hashed | Унификация user_id/session_id | Нужна логика выбора shard_key |

---

## Задание 8: Выявление и устранение горячих шардов

### 8.1. Ключевые метрики мониторинга

| Метрика | Warning | Critical | Действие |
|---------|---------|----------|----------|
| Ops/s на шард | >1.5x от среднего | >2x | Проверить чанки / Мигрировать |
| CPU | >70% | >90% | Настроить балансировщик / Добавить шард |
| Дисбаланс чанков | >30% | >50% | Включить балансировщик / Принудительная балансировка |
| Jumbo chunks | >5 | >20 | Увеличить chunkSize / Разделить чанки |
| Запросы к electronics | >50% | >70% | Выделенный шард для категории |

### 8.2. Скрипты диагностики

**Проверка баланса чанков:**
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
```

**Анализ нагрузки:**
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
```

### 8.3. Стратегии устранения

**1. Балансировщик:**
```javascript
sh.startBalancer();
use config
db.settings.updateOne({ _id: "balancer" }, { $set: { 
  stoppingThreshold: 1.2, chunkSize: 64 
}}, { upsert: true });
```

**2. Ручная миграция:**
```javascript
function rebalanceHotChunks(dbName, collName, from, to, count) {
  const chunks = db.getSiblingDB("config").chunks.find({
    ns: `${dbName}.${collName}`, shard: from
  }).sort({ min: 1 }).limit(count).toArray();
  chunks.forEach(chunk => {
    db.adminCommand({ moveChunk: `${dbName}.${collName}`, find: chunk.min, to });
  });
}
```

**3. Выделенный шард для электроники:**
```javascript
db.adminCommand({ addShardToZone: "shard04", zone: "electronics_zone" });
db.adminCommand({
  updateZoneKeyRange: "mobile_world.products",
  min: { category: "electronics", _id: MinKey },
  max: { category: "electronics", _id: MaxKey },
  zone: "electronics_zone"
});
```

---

## Задание 9: Read Preferences и консистентность

### 9.1. Таблица операций чтения

| Коллекция | Операция | Read Preference | Max Lag | Обоснование |
|-----------|----------|-----------------|---------|-------------|
| **products** | Просмотр товара | `secondaryPreferred` | 10 сек | Кэш в браузере всё равно задерживает |
| **products** | Поиск в каталоге | `secondaryPreferred` | 10 сек | Read-heavy, eventual OK |
| **products** | **Проверка остатков** | **`primary`** | **0 сек** | **Риск продажи отсутствующего товара** |
| **orders** | История заказов | `secondaryPreferred` | 5 сек | Пользователь не заметит задержку |
| **orders** | **Статус заказа** | **`primary`** | **1 сек** | **Ожидание актуального статуса** |
| **orders** | **Создание заказа** | **`primary`** | **0 сек** | **Финансовая операция** |
| **carts** | **Чтение корзины** | **`primary`** | **0 сек** | **Рассинхронизация UI** |
| **carts** | **Добавление товара** | **`primary`** | **0 сек** | **Немедленное отражение** |
| **carts** | Рассылка abandoned | `secondaryPreferred` | 5 мин | Фоновый процесс |

### 9.2. Настройка в приложении

```javascript
// Коннектор для чтения (каталог, история)
const readClient = new MongoClient(uri, {
  readPreference: 'secondaryPreferred',
  maxStalenessSeconds: 10
});

// Коннектор для записи и критичного чтения
const writeClient = new MongoClient(uri, {
  readPreference: 'primary'
});

// Проверка остатков — только primary
const stock = await writeClient.db('mobile_world')
  .collection('products')
  .findOne({ _id: productId }, { readPreference: ReadPreference.PRIMARY });

// Корзина — только primary
const cart = await writeClient.db('mobile_world')
  .collection('carts')
  .findOne({ user_id, status: 'active' }, { readPreference: ReadPreference.PRIMARY });
```

### 9.3. Риски и митигация

| Риск | Вероятность | Влияние | Митигация |
|------|-------------|---------|-----------|
| Продажа отсутствующего товара | Средняя | Высокое | Проверка остатков на primary |
| Рассинхронизация корзины | Средняя | Высокое | Все операции с корзиной — primary |
| Lost update | Средняя | Среднее | Optimistic locking (version field) |

---

## Задание 10: Миграция на Cassandra

### 10.1. Классификация данных

| Сущность | Критичность | Запись | Чтение | Решение |
|----------|-------------|--------|--------|---------|
| **Корзины (active)** | Высокая | Очень высокая | Очень высокая | **Cassandra** |
| **Сессии** | Высокая | Высокая | Очень высокая | **Cassandra** |
| **События кликов** | Низкая | Очень высокая | Низкая | **Cassandra** |
| **История заказов** | Низкая | Низкая | Средняя | **Cassandra** |
| **Заказы** | Средняя | Высокая | Средняя | MongoDB (strong consistency) |
| **Остатки** | Средняя | Высокая | Высокая | MongoDB (транзакции) |

### 10.2. Модель данных Cassandra

**Keyspace:**
```cql
CREATE KEYSPACE mobile_world 
WITH replication = {
    'class': 'NetworkTopologyStrategy',
    'datacenter1': 3
};
```

**Корзины:**
```cql
CREATE TYPE item (
    product_id uuid,
    quantity int,
    price decimal,
    added_at timestamp
);

CREATE TABLE carts (
    cart_id uuid,
    user_id uuid,
    session_id text,
    status text,
    items frozen<list<item>>,
    created_at timestamp,
    updated_at timestamp,
    PRIMARY KEY (cart_id)
);

CREATE TABLE user_carts (
    user_id uuid,
    cart_id uuid,
    status text,
    updated_at timestamp,
    PRIMARY KEY (user_id, status, updated_at)
) WITH CLUSTERING ORDER BY (status ASC, updated_at DESC);
```

**Partition Key:** `cart_id` (UUID, равномерное распределение)  
**Clustering Keys:** `(user_id, status, updated_at)` — поиск активной корзины

**Сессии:**
```cql
CREATE TABLE sessions (
    session_id text,
    user_id uuid,
    data map<text, text>,
    created_at timestamp,
    last_accessed_at timestamp,
    expires_at timestamp,
    PRIMARY KEY (session_id)
) WITH default_time_to_expire = 86400;
```

**События:**
```cql
CREATE TABLE events (
    event_id timeuuid,
    user_id uuid,
    event_type text,
    product_id uuid,
    created_at timestamp,
    PRIMARY KEY (user_id, created_at, event_id)
) WITH CLUSTERING ORDER BY (created_at DESC, event_id DESC)
   AND default_time_to_live = 2592000;
```

**История заказов:**
```cql
CREATE TABLE order_history (
    order_id uuid,
    user_id uuid,
    order_date timestamp,
    status text,
    total_amount decimal,
    PRIMARY KEY (user_id, order_date, order_id)
) WITH CLUSTERING ORDER BY (order_date DESC, order_id DESC);

CREATE TABLE orders_by_id (
    order_id uuid,
    user_id uuid,
    order_date timestamp,
    PRIMARY KEY (order_id)
);
```

### 10.3. Стратегии обеспечения целостности

| Сущность | Hinted Handoff | Read Repair | Anti-Entropy | CL (Write) | CL (Read) |
|----------|---------------|-------------|--------------|------------|-----------|
| **Корзины** | 3 часа | BLOCKING | Ежедневно | QUORUM | QUORUM |
| **Сессии** | 3 часа | NONE | Еженедельно | ONE | ONE |
| **События** | 3 часа | NONE | Еженедельно | ONE | ONE |
| **История** | 1 час |BACKGROUND | Ежедневно | QUORUM | QUORUM |

**Настройка:**
```cql
ALTER TABLE carts WITH read_repair = 'BLOCKING';
ALTER TABLE sessions WITH read_repair = 'NONE';
ALTER TABLE events WITH read_repair = 'NONE';
```

**Мониторинг:**
```bash
nodetool tpstats | grep HintedHandoff
nodetool repair mobile_world carts
```

---

## Приложения

### A. Диаграммы

См. файлы в `docs/diagrams/`:
- `task-7-1.drawio` — Визуализация стратегий шардирования
- `task-8-1.drawio` — Система мониторинга горячих шардов
- `task-10-1.drawio` — Архитектура миграции на Cassandra

### B. Команды для развёртывания

**MongoDB:**
```bash
cd sharding-repl-cache
docker compose up -d
docker exec mongos1 mongosh --port 27017
```

**Cassandra:**
```bash
cqlsh -e "CREATE KEYSPACE mobile_world WITH replication = {...};"
cqlsh -f schema_carts.cql
nodetool status
```

### C. Ссылки

- [Документация MongoDB Sharding](https://www.mongodb.com/docs/manual/sharding/)
- [Документация Cassandra](https://cassandra.apache.org/doc/latest/)
- [Read Preferences](https://www.mongodb.com/docs/manual/core/read-preference/)
