# Стратегии шардирования коллекций MongoDB

## Обзор

В данном документе описаны схемы коллекций `orders`, `products` и `carts` для онлайн-магазина «Мобильный мир», а также выбраны стратегии шардирования для каждой коллекции.

---

## 1. Коллекция `orders` (Заказы)

### Схема коллекции

```json
{
  "$jsonSchema": {
    "bsonType": "object",
    "required": ["_id", "customer_id", "order_date", "items", "status", "total_amount", "geo_zone"],
    "properties": {
      "_id": {
        "bsonType": "objectId",
        "description": "Уникальный идентификатор заказа"
      },
      "customer_id": {
        "bsonType": "objectId",
        "description": "Идентификатор клиента"
      },
      "order_date": {
        "bsonType": "date",
        "description": "Дата и время оформления заказа"
      },
      "items": {
        "bsonType": "array",
        "description": "Список заказанных товаров",
        "items": {
          "bsonType": "object",
          "properties": {
            "product_id": { "bsonType": "objectId" },
            "name": { "bsonType": "string" },
            "quantity": { "bsonType": "int" },
            "price": { "bsonType": "double" }
          }
        }
      },
      "status": {
        "bsonType": "string",
        "enum": ["pending", "confirmed", "processing", "shipped", "delivered", "cancelled"],
        "description": "Статус заказа"
      },
      "total_amount": {
        "bsonType": "double",
        "description": "Общая сумма заказа"
      },
      "geo_zone": {
        "bsonType": "string",
        "description": "Геозона заказа (например, 'moscow', 'spb', 'ekb')"
      }
    }
  }
}
```

### Анализ операций

| Операция | Частота | Описание |
|----------|---------|----------|
| Создание заказа | Высокая | Вставка нового документа при оформлении заказа |
| Поиск по customer_id | Высокая | Получение истории заказов пользователя |
| Поиск по _id | Средняя | Проверка статуса конкретного заказа |
| Обновление status | Средняя | Изменение статуса заказа |

### Выбор шард-ключа

**Рекомендуемая стратегия: Hashed shard key по `customer_id`**

```javascript
// Включение шардирования для базы
use mobile_world
db.adminCommand({ enableSharding: "mobile_world" })

// Создание hashed индекса
db.orders.createIndex({ customer_id: "hashed" })

// Настройка шардирования
db.adminCommand({
  shardCollection: "mobile_world.orders",
  key: { customer_id: "hashed" }
})
```

### Обоснование выбора

| Критерий | Объяснение |
|----------|------------|
| **Локализация запросов** | Все заказы одного клиента хранятся на одном шарде → запросы истории не требуют scatter-gather |
| **Равномерное распределение** | Hashed распределение предотвращает горячие точки от VIP-клиентов с большим числом заказов |
| **Масштабируемость записи** | Новые заказы разных клиентов распределяются по всем шардам |
| **Совместимость с TTL** | Можно добавить TTL индекс для архивации старых заказов |

### Вторичные индексы

```javascript
// Для поиска по статусу в рамках заказов пользователя
db.orders.createIndex({ customer_id: 1, status: 1 })

// Для поиска по дате (отчёты, аналитика)
db.orders.createIndex({ order_date: -1 })

// Для поиска по геозоне (логистика)
db.orders.createIndex({ geo_zone: 1, order_date: -1 })
```

---

## 2. Коллекция `products` (Товары)

### Схема коллекции

```json
{
  "$jsonSchema": {
    "bsonType": "object",
    "required": ["_id", "name", "category", "price", "stock_by_zone"],
    "properties": {
      "_id": {
        "bsonType": "objectId",
        "description": "Уникальный идентификатор товара"
      },
      "name": {
        "bsonType": "string",
        "description": "Наименование товара"
      },
      "category": {
        "bsonType": "string",
        "description": "Категория товара (например, 'smartphones', 'laptops', 'audio')"
      },
      "price": {
        "bsonType": "double",
        "description": "Цена товара"
      },
      "stock_by_zone": {
        "bsonType": "object",
        "description": "Остатки товара по геозонам",
        "properties": {
          "moscow": { "bsonType": "int" },
          "spb": { "bsonType": "int" },
          "ekb": { "bsonType": "int" },
          "kaliningrad": { "bsonType": "int" }
        }
      },
      "attributes": {
        "bsonType": "object",
        "description": "Дополнительные атрибуты (цвет, размер, вес и т.д.)"
      },
      "description": {
        "bsonType": "string",
        "description": "Описание товара"
      }
    }
  }
}
```

### Анализ операций

| Операция | Частота | Описание |
|----------|---------|----------|
| Обновление stock_by_zone | Очень высокая | Списывание остатков при покупках |
| Поиск по _id | Высокая | Просмотр страницы товара |
| Поиск по category + price | Высокая | Фильтрация в каталоге |
| Создание товара | Низкая | Добавление новых товаров |

### Выбор шард-ключа

**Рекомендуемая стратегия: Hashed shard key по `_id`**

```javascript
// Создание hashed индекса
db.products.createIndex({ _id: "hashed" })

// Настройка шардирования
db.adminCommand({
  shardCollection: "mobile_world.products",
  key: { _id: "hashed" }
})
```

### Обоснование выбора

| Критерий | Объяснение |
|----------|------------|
| **Равномерная запись** | Частые обновления остатков распределяются по всем шардам, предотвращая contention |
| **Защита от горячих точек** | При флэш-сейлах популярные товары не создают нагрузку на один шард |
| **Эффективный поиск по _id** | Поиск страницы товара идёт напрямую к нужному шарду |
| **Независимость от категорий** | Категории имеют неравномерное распределение (электроника > книг), hashed `_id` решает эту проблему |

### Альтернативная стратегия (для больших каталогов)

Если каталог > 100M товаров и поиск по категории критичен:

```javascript
// Составной ключ: category + hashed _id
db.products.createIndex({ category: 1, _id: "hashed" })

db.adminCommand({
  shardCollection: "mobile_world.products",
  key: { category: 1, _id: "hashed" }
})
```

**Преимущества:**
- Запросы по категории направляются к ограниченной группе шардов
- Hashed `_id` внутри категории обеспечивает равномерное распределение

### Вторичные индексы

```javascript
// Для фильтрации по цене в категории
db.products.createIndex({ category: 1, price: 1 })

// Для поиска по названию (текстовый поиск)
db.products.createIndex({ name: "text", description: "text" })

// Для поиска по атрибутам
db.products.createIndex({ "attributes.brand": 1 })
```

---

## 3. Коллекция `carts` (Корзины)

### Схема коллекции

```json
{
  "$jsonSchema": {
    "bsonType": "object",
    "required": ["_id", "shard_key", "items", "status", "created_at", "updated_at"],
    "properties": {
      "_id": {
        "bsonType": "objectId",
        "description": "Уникальный идентификатор корзины"
      },
      "shard_key": {
        "bsonType": "string",
        "description": "Вычисляемое поле: user_id (если есть) или session_id"
      },
      "user_id": {
        "bsonType": "objectId",
        "description": "Идентификатор пользователя (для авторизованных)"
      },
      "session_id": {
        "bsonType": "string",
        "description": "Идентификатор сессии (для гостей)"
      },
      "items": {
        "bsonType": "array",
        "description": "Список товаров в корзине",
        "items": {
          "bsonType": "object",
          "properties": {
            "product_id": { "bsonType": "objectId" },
            "quantity": { "bsonType": "int" },
            "added_at": { "bsonType": "date" }
          }
        }
      },
      "status": {
        "bsonType": "string",
        "enum": ["active", "ordered", "abandoned"],
        "description": "Статус корзины"
      },
      "created_at": {
        "bsonType": "date",
        "description": "Дата и время создания"
      },
      "updated_at": {
        "bsonType": "date",
        "description": "Дата и время последнего обновления"
      },
      "expires_at": {
        "bsonType": "date",
        "description": "Время удаления (TTL) для автоматической очистки"
      }
    }
  }
}
```

### Анализ операций

| Операция | Частота | Описание |
|----------|---------|----------|
| Создание корзины | Высокая | При заходе гостя или нового пользователя |
| Чтение активной корзины | Очень высокая | По `{user_id, status: "active"}` или `{session_id, status: "active"}` |
| Добавление/удаление товара | Очень высокая | Обновление массива items |
| Слияние корзин | Средняя | При логине: guest → user |
| Отметка как ordered | Средняя | При оформлении заказа |
| TTL-очистка | Фоновая | Удаление старых abandoned корзин |

### Выбор шард-ключа

**Рекомендуемая стратегия: Hashed shard key по вычисляемому полю `shard_key`**

```javascript
// Создание hashed индекса
db.carts.createIndex({ shard_key: "hashed" })

// Настройка шардирования
db.adminCommand({
  shardCollection: "mobile_world.carts",
  key: { shard_key: "hashed" }
})

// TTL индекс для автоматической очистки (30 дней)
db.carts.createIndex({ expires_at: 1 }, { expireAfterSeconds: 0 })
```

### Логика установки shard_key

```javascript
// При создании корзины
function createCart(userId, sessionId) {
  const shardKey = userId || sessionId;
  
  db.carts.insertOne({
    _id: new ObjectId(),
    shard_key: shardKey,
    user_id: userId || null,
    session_id: sessionId,
    items: [],
    status: "active",
    created_at: new Date(),
    updated_at: new Date(),
    expires_at: new Date(Date.now() + 30 * 24 * 60 * 60 * 1000) // 30 дней
  });
}
```

### Обоснование выбора

| Критерий | Объяснение |
|----------|------------|
| **Единый ключ доступа** | `shard_key` унифицирует доступ по `user_id` и `session_id` |
| **Локализация корзины** | Все операции с корзиной пользователя/гостя идут к одному шарду |
| **Эффективное слияние** | При логине читаем гостевую корзину и добавляем в пользовательскую (оба запроса локализованы) |
| **Равномерное распределение** | Hashed распределение предотвращает перекос при большом числе гостей |
| **TTL-очистка** | TTL индекс работает независимо от шард-ключа |

### Вторичные индексы

```javascript
// Для поиска активных корзин по user_id (альтернативный путь)
db.carts.createIndex({ user_id: 1, status: 1 })

// Для поиска активных корзин по session_id (альтернативный путь)
db.carts.createIndex({ session_id: 1, status: 1 })

// Для аналитики abandoned корзин
db.carts.createIndex({ status: 1, updated_at: -1 })
```

---

## Сводная таблица стратегий шардирования

| Коллекция | Шард-ключ | Тип | Обоснование |
|-----------|-----------|-----|-------------|
| `orders` | `customer_id` | Hashed | Запросы истории по пользователю, равномерное распределение |
| `products` | `_id` | Hashed | Частые обновления остатков, защита от горячих точек |
| `carts` | `shard_key` | Hashed | Унифицированный доступ по user_id/session_id |

---

## Команды настройки шардирования (полный скрипт)

```javascript
// Подключение к mongos
// mongosh --host mongos1:27017

// 1. Включение шардирования для базы данных
use mobile_world
db.adminCommand({ enableSharding: "mobile_world" })

// 2. Настройка orders
db.orders.createIndex({ customer_id: "hashed" })
db.adminCommand({
  shardCollection: "mobile_world.orders",
  key: { customer_id: "hashed" }
})

// 3. Настройка products
db.products.createIndex({ _id: "hashed" })
db.adminCommand({
  shardCollection: "mobile_world.products",
  key: { _id: "hashed" }
})

// 4. Настройка carts
db.carts.createIndex({ shard_key: "hashed" })
db.carts.createIndex({ expires_at: 1 }, { expireAfterSeconds: 0 })
db.adminCommand({
  shardCollection: "mobile_world.carts",
  key: { shard_key: "hashed" }
})

// 5. Проверка статуса шардирования
db.adminCommand({ listShards: 1 })
sh.status()
```

---

## Рекомендации по мониторингу

1. **Балансировка чанков:**
   ```javascript
   // Проверка распределения чанков
   db.printShardingStatus(true)
   
   // Ручная балансировка при необходимости
   sh.moveChunk("mobile_world.orders", { customer_id: ObjectId("...") }, "shard02")
   ```

2. **Мониторинг горячих точек:**
   ```javascript
   // Статистика по операциям на шардах
   db.adminCommand({ top: 1 })
   ```

3. **Оптимизация запросов:**
   ```javascript
   // Анализ планов запросов
   db.orders.find({ customer_id: ObjectId("...") }).explain("executionStats")
   ```

---

## Диаграмма архитектуры шардирования

См. файл `docs/diagrams/task-7-1.drawio` для визуального представления стратегий шардирования.
