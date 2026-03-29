# Миграция на Cassandra: модель данных и стратегии

## Задание 10.1: Анализ критически важных данных

### Классификация данных интернет-магазина

| Сущность | Критичность | Запись | Чтение | Требования |
|----------|-------------|--------|--------|------------|
| **Корзины (active)** | Высокая | Очень высокая | Очень высокая | Low latency, eventual OK |
| **Сессии пользователей** | Высокая | Высокая | Очень высокая | Low latency, eventual OK |
| **Заказы (новые)** | Средняя | Высокая | Средняя | Strong consistency |
| **История заказов** | Низкая | Низкая | Средняя | Read-heavy, eventual OK |
| **Товары (каталог)** | Низкая | Низкая | Очень высокая | Read-heavy, cacheable |
| **Остатки товаров** | Средняя | Высокая | Высокая | Strong consistency |
| **События кликов** | Низкая | Очень высокая | Низкая | Write-heavy, eventual OK |
| **Рекомендации** | Низкая | Средняя | Высокая | Read-heavy, eventual OK |

### Что переносим на Cassandra

**Переносим:**

1. **Корзины (carts)** — высокая запись/чтение, tolerate eventual consistency
2. **Сессии (sessions)** — высокая запись/чтение, low latency критично
3. **События кликов/просмотров (events)** — write-heavy, eventual consistency
4. **История заказов (order_history)** — read-heavy по user_id, eventual OK

**Оставляем в MongoDB:**

1. **Заказы (orders)** — требуется strong consistency для финансовых операций
2. **Остатки товаров (inventory)** — требуется strong consistency, транзакции
3. **Платежи (payments)** — ACID требования

### Обоснование выбора

| Сущность | Почему Cassandra | Почему не MongoDB |
|----------|-----------------|-------------------|
| **Корзины** | Linear scalability записи, no rebalancing | Range sharding → rebalancing в пик |
| **Сессии** | Встроенный TTL, низкая latency записи | Требует индексов, slower writes |
| **События** | Write-optimized, time-series данные | Не оптимизирована для time-series |
| **История заказов** | Partition по user_id, быстрый доступ | Range queries медленнее |

---

## Задание 10.2: Концептуальная модель данных

### 1. Корзины (carts)

```cql
CREATE KEYSPACE mobile_world 
WITH replication = {
    'class': 'NetworkTopologyStrategy',
    'datacenter1': 3
};

USE mobile_world;

-- Основная таблица корзин
CREATE TABLE carts (
    cart_id uuid,
    user_id uuid,
    session_id text,
    status text,              -- active, ordered, abandoned
    items frozen<list<item>>, -- список товаров
    created_at timestamp,
    updated_at timestamp,
    PRIMARY KEY (cart_id)
);

-- Таблица для быстрого поиска активной корзины пользователя
CREATE TABLE user_carts (
    user_id uuid,
    cart_id uuid,
    status text,
    updated_at timestamp,
    PRIMARY KEY (user_id, status, updated_at)
) WITH CLUSTERING ORDER BY (status ASC, updated_at DESC);

-- Таблица для гостевых корзин (по session_id)
CREATE TABLE session_carts (
    session_id text,
    cart_id uuid,
    status text,
    updated_at timestamp,
    PRIMARY KEY (session_id, status, updated_at)
) WITH CLUSTERING ORDER BY (status ASC, updated_at DESC);

-- Тип данных для items
CREATE TYPE item (
    product_id uuid,
    quantity int,
    price decimal,
    added_at timestamp
);
```

**Partition Key:** `cart_id` (UUID, равномерное распределение)

**Clustering Keys:** 
- `user_carts`: `(user_id, status, updated_at)` — быстрый поиск активной корзины пользователя
- `session_carts`: `(session_id, status, updated_at)` — поиск гостевой корзины

**Обоснование:**
- UUID предотвращает hot partitions (в отличие от sequential ID)
- Отдельные таблицы для user_id и session_id избегают hot spots при слиянии корзин
- TTL можно настроить на уровне таблицы для автоматической очистки abandoned корзин

```cql
-- Пример с TTL для автоматической очистки (30 дней)
ALTER TABLE user_carts WITH default_time_to_live = 2592000;
```

---

### 2. Сессии пользователей (sessions)

```cql
CREATE TABLE sessions (
    session_id text,
    user_id uuid,
    data map<text, text>,     -- произвольные данные сессии
    created_at timestamp,
    last_accessed_at timestamp,
    expires_at timestamp,
    PRIMARY KEY (session_id)
) WITH default_time_to_expire = 86400;  -- 24 часа TTL

-- Индекс для поиска сессий пользователя (если нужно)
CREATE INDEX ON sessions(user_id);
```

**Partition Key:** `session_id` (random string, равномерное распределение)

**Обоснование:**
- Сессии имеют естественный TTL → встроенная очистка
- Высокая запись (каждый запрос обновляет `last_accessed_at`)
- Чтение по session_id → точечный доступ к одному partition

---

### 3. События кликов/просмотров (events)

```cql
CREATE TABLE events (
    event_id timeuuid,
    user_id uuid,
    event_type text,          -- click, view, add_to_cart
    product_id uuid,
    page_url text,
    metadata map<text, text>,
    created_at timestamp,
    PRIMARY KEY (user_id, created_at, event_id)
) WITH CLUSTERING ORDER BY (created_at DESC, event_id DESC)
   AND default_time_to_live = 2592000;  -- 30 дней

-- Таблица для аналитики по продуктам
CREATE TABLE product_events (
    event_id timeuuid,
    product_id uuid,
    event_type text,
    user_id uuid,
    created_at timestamp,
    PRIMARY KEY (product_id, created_at, event_id)
) WITH CLUSTERING ORDER BY (created_at DESC, event_id DESC)
   AND default_time_to_live = 2592000;
```

**Partition Key:** `user_id` (для user events), `product_id` (для product events)

**Clustering Keys:** `(created_at, event_id)` — time-series доступ

**Обоснование:**
- TimeUUID гарантирует уникальность и сортировку по времени
- Partition по user_id → быстрый доступ к истории пользователя
- TTL автоматически удаляет старые события
- Две таблицы для разных query patterns (denormalization)

---

### 4. История заказов (order_history)

```cql
CREATE TABLE order_history (
    order_id uuid,
    user_id uuid,
    order_date timestamp,
    status text,
    total_amount decimal,
    items frozen<list<item>>,
    PRIMARY KEY (user_id, order_date, order_id)
) WITH CLUSTERING ORDER BY (order_date DESC, order_id DESC);

-- Таблица для поиска заказа по ID
CREATE TABLE orders_by_id (
    order_id uuid,
    user_id uuid,
    order_date timestamp,
    status text,
    total_amount decimal,
    PRIMARY KEY (order_id)
);
```

**Partition Key:** `user_id` (для истории), `order_id` (для поиска по ID)

**Clustering Keys:** `(order_date, order_id)` — сортировка по дате

**Обоснование:**
- Две таблицы для разных query patterns (Cassandra pattern)
- Partition по user_id → все заказы пользователя на одном partition
- Clustering по дате → быстрая пагинация истории

---

### Защита от горячих партиций

**Проблема:** При шардировании по `user_id` популярные пользователи создают hot partitions.

**Решение для events:**

```cql
-- Bucketing для равномерного распределения
CREATE TABLE events_bucketed (
    bucket int,                    -- 0-99
    event_id timeuuid,
    user_id uuid,
    event_type text,
    created_at timestamp,
    PRIMARY KEY ((user_id, bucket), created_at, event_id)
) WITH CLUSTERING ORDER BY (created_at DESC, event_id DESC);
```

```python
# В приложении
bucket = hash(user_id) % 100  # 100 бакетов на пользователя
```

**Преимущества:**
- Распределение записи по 100 partition'ам
- Чтение всё ещё эффективное (query по всем 100 бакетам)
- Нет hot spots при вирусном контенте

---

### Сравнение с MongoDB

| Аспект | MongoDB (Range Sharding) | Cassandra (Consistent Hashing) |
|--------|-------------------------|-------------------------------|
| **Добавление узла** | Полный rebalancing данных | Только 1/N данных мигрирует |
| **Hot spots** | Возможны при range key | Минимизированы hash function |
| **Запись** | Зависит от shard key | Linear scalability |
| **Чтение** | Зависит от индексов | O(1) по partition key |

---

## Задание 10.3: Стратегии обеспечения целостности

### Обзор стратегий

| Стратегия | Когда работает | Latency impact | Consistency guarantee |
|-----------|---------------|----------------|----------------------|
| **Hinted Handoff** | Временная недоступность узла | Низкий | Eventual |
| **Read Repair** | При чтении данных | Средний | Eventual → Strong |
| **Anti-Entropy (Repair)** | Фоновый процесс | Нет | Eventual |

---

### 1. Hinted Handoff

**Как работает:**
- Если целевой узел недоступен, координатор записывает hint на другой узел
- Когда узел возвращается, hint доставляется

**Настройка:**
```cql
-- В cassandra.yaml
hinted_handoff_enabled: true
max_hint_window_in_ms: 10800000  # 3 часа
hinted_handoff_throttle_in_kb: 1024
```

**Для каких сущностей:**

| Сущность | Применять? | Обоснование |
|----------|-----------|-------------|
| **Корзины** | ✅ Да | Eventual consistency допустима, запись не должна блокироваться |
| **Сессии** | ✅ Да | TTL сессий > window handoff, данные не потеряются |
| **События** | ✅ Да | Потеря нескольких событий допустима |
| **История заказов** | ⚠️ Ограниченно | Важные данные, но eventual OK для истории |

**Компромисс:**
- ✅ Запись не блокируется при временной недоступности
- ⚠️ Данные могут быть неактуальны в течение window (3 часа)

---

### 2. Read Repair

**Как работает:**
- При чтении с `CL > ONE` координатор сравнивает версии данных
- Если есть расхождения → обновляет устаревшие реплики

**Типы:**
- **Blocking Read Repair** (Cassandra < 4.0): в фоне, до возврата ответа
- **Background Read Repair** (Cassandra 4.0+): асинхронно

**Настройка:**
```cql
-- В cassandra.yaml
read_request_timeout_in_ms: 5000
repair_session_max_tree_depth: 18

-- На уровне таблицы
ALTER TABLE carts WITH read_repair = 'BLOCKING';
ALTER TABLE sessions WITH read_repair = 'NONE';
ALTER TABLE events WITH read_repair = 'NONE';
```

**Для каких сущностей:**

| Сущность | Применять? | Обоснование |
|----------|-----------|-------------|
| **Корзины** | BLOCKING | Критично видеть актуальную корзину |
| **Сессии** | NONE | TTL сессий короткий, eventual OK |
| **События** | NONE | Write-once данные, не обновляются |
| **История заказов** | BACKGROUND | Важно, но не критично к задержке |

**Компромисс:**
- Автоматическое исправление расхождений
- Увеличивает latency чтения (blocking)

---

### 3. Anti-Entropy Repair (Incremental Repair)

**Как работает:**
- Фоновый процесс сравнивает Merkle trees реплик
- Обнаруживает и исправляет расхождения

**Настройка:**
```bash
# Запуск repair вручную
nodetool repair mobile_world carts

# Автоматический repair (Cassandra 4.0+)
# В cassandra.yaml
automatic_sstable_upgrade: true
repair_session_percentage: 10
```

**Расписание:**
```bash
# Cron для ежедневного repair
0 3 * * * nodetool repair mobile_world --full
```

**Для каких сущностей:**

| Сущность | Частота | Обоснование |
|----------|---------|-------------|
| **Корзины** | Ежедневно | Критичные данные, короткий TTL |
| **Сессии** | Еженедельно | TTL короткий, данные быстро устаревают |
| **События** | Еженедельно | Большой объём, eventual consistency |
| **История заказов** | Ежедневно | Важные данные, должны быть консистентны |

**Компромисс:**
- Гарантированная eventual consistency
- Потребляет ресурсы (CPU, network, disk I/O)

---

### Сводная таблица стратегий

| Сущность | Hinted Handoff | Read Repair | Anti-Entropy | Consistency Level (Write) | Consistency Level (Read) |
|----------|---------------|-------------|--------------|---------------------------|--------------------------|
| **Корзины** | 3 часа | BLOCKING | Ежедневно | QUORUM | QUORUM |
| **Сессии** | 3 часа | NONE | Еженедельно | ONE | ONE |
| **События** | 3 часа | NONE | Еженедельно | ONE | ONE |
| **История заказов** | 1 час | BACKGROUND | Ежедневно | QUORUM | QUORUM |

---

### Обоснование выбора Consistency Levels

**Корзины (QUORUM/QUORUM):**
```
R + W > N  → Strong consistency
3 + 3 > 4  → 6 > 4 ✓
```
- Критично видеть актуальную корзину
- Пользователь не должен терять добавленные товары

**Сессии (ONE/ONE):**
```
R + W ≤ N  → Eventual consistency
1 + 1 ≤ 4  → 2 ≤ 4 ✓
```
- Сессии имеют TTL, данные быстро устаревают
- Потеря сессии → пользователь просто залогинится снова

**События (ONE/ONE):**
- Write-heavy нагрузка, latency критично
- Потеря нескольких событий допустима для аналитики

**История заказов (QUORUM/QUORUM):**
- Пользователь ожидает видеть свои заказы
- Strong consistency для финансовых данных

---

### Мониторинг целостности

```bash
# Проверка pending hints
nodetool tpstats | grep HintedHandoff

# Проверка статуса repair
nodetool netstats

# Проверка расхождений (before repair)
nodetool verify mobile_world carts

# Метрики для Prometheus
- cassandra_coordination_read_repairs
- cassandra_coordination_write_repairs
- cassandra_storage_pending_compactions
```

---

### Диагностика проблем

**Проблема:** Высокая latency записи

```bash
# Проверка hint queue
nodetool tpstats

# Решение: увеличить hinted_handoff_throttle_in_kb
```

**Проблема:** Расхождения данных между репликами

```bash
# Запуск repair
nodetool repair mobile_world carts -full

# Решение: настроить автоматический repair
```

**Проблема:** Hot partition

```cql
-- Проверка размера partition
SELECT partition_size FROM system.size_estimates 
WHERE keyspace_name = 'mobile_world' AND table_name = 'carts';

-- Решение: добавить bucketing
```

---

## Итоговая архитектура

```
┌─────────────────────────────────────────────────────────────┐
│                     Приложение                               │
├─────────────────────────────────────────────────────────────┤
│  Корзины  │  Сессии   │  События   │  История  │  Заказы   │
│  (C*)     │  (C*)     │  (C*)      │  (C*)     │  (Mongo)  │
└─────────────────────────────────────────────────────────────┘
         │          │           │           │           │
         ▼          ▼           ▼           ▼           ▼
┌─────────────────────────────────────────────────────────────┐
│                  Cassandra Cluster                           │
│  ┌─────────┐  ┌─────────┐  ┌─────────┐                     │
│  │ Node 1  │  │ Node 2  │  │ Node 3  │  RF=3, N=4          │
│  └─────────┘  └─────────┘  └─────────┘                     │
└─────────────────────────────────────────────────────────────┘
         │          │           │
         ▼          ▼           ▼
┌─────────────────────────────────────────────────────────────┐
│              Стратегии целостности                           │
│  Hinted Handoff: 3 часа                                     │
│  Read Repair: Blocking (carts), None (sessions, events)     │
│  Anti-Entropy: Daily (carts, history), Weekly (sessions)    │
└─────────────────────────────────────────────────────────────┘
```

---

## Команды для развёртывания

```bash
# Создание keyspace
cqlsh -e "CREATE KEYSPACE mobile_world WITH replication = {
    'class': 'NetworkTopologyStrategy',
    'datacenter1': 3
};"

# Создание таблиц
cqlsh -f schema_carts.cql
cqlsh -f schema_sessions.cql
cqlsh -f schema_events.cql
cqlsh -f schema_order_history.cql

# Настройка repair
echo "0 3 * * * nodetool repair mobile_world carts" | crontab -

# Мониторинг
nodetool status
nodetool tpstats
nodetool compactionstats
```
