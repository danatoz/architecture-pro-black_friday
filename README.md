# pymongo-api — MongoDB Sharded Cluster с репликацией и кэшированием

## Структура репозитория

```
.
├── api_app/                    # FastAPI приложение
├── sharding-repl-cache/        # **Основное решение (задания 2-4)**
│   ├── compose.yaml            # Docker Compose с шардированием + репликацией + Valkey
│   ├── scripts/                # Скрипты инициализации кластера
│   ├── api_app/                # Копия приложения
│   └── README.md               # Локальная документация
├── mongo-sharding/             # Задание 1 (базовое шардирование)
├── mongo-sharding-repl/        # Задание 2 (шардирование + репликация)
├── docs/                       # Документация и диаграммы
│   ├── diagrams/               # Draw.io схемы
│   ├── task7/                  # Стратегии шардирования
│   ├── task8/                  # Горячие шарды
│   ├── task9/                  # Read preferences
│   ├── task10/                 # Миграция на Cassandra
│   └── architecture-document.md  # **ЕДИНЫЙ ДОКУМЕНТ (задания 7-10)**
├── scripts/                    # Общие скрипты
├── compose.yaml                # Базовая конфигурация (задание 1)
└── README.md                   # Этот файл
```

---

## Архитектурный документ (задания 7-10)

**Единый документ:** [`docs/architecture-document.md`](docs/architecture-document.md)

Содержит:
- **Задание 7:** Стратегии шардирования MongoDB (схемы, шард-ключи, команды)
- **Задание 8:** Метрики мониторинга и устранение горячих шардов
- **Задание 9:** Read Preferences и консистентность данных
- **Задание 10:** Миграция на Cassandra (модель данных, partition key, стратегии)

---

## Быстрый старт (для ревьюера)

**Основное решение находится в директории `sharding-repl-cache/`** — оно содержит полную реализацию заданий 2, 3 и 4.

### Шаг 1: Запуск кластера

```bash
cd sharding-repl-cache
docker compose up -d
```

### Шаг 2: Ожидание инициализации

Кластер автоматически инициализируется через sidecar-контейнеры. Это занимает ~30-60 секунд.

Проверка статуса:

```bash
# Проверка что все контейнеры запущены
docker compose ps

# Проверка что mongo-init завершён успешно
docker compose logs mongo-init | tail -20
```

### Шаг 3: Проверка работы

```bash
# API доступно на http://localhost:8080
curl http://localhost:8080

# Swagger документация: http://localhost:8080/docs
```

---

## Архитектура кластера

- [Диаграмма](./docs/diagrams/task-6-1.drawio)

### Компоненты

| Компонент | Количество | Описание |
|-----------|------------|----------|
| **Config Servers** | 2 | Хранят метаданные кластера (replica set) |
| **Shards** | 2 | Данные распределены по `hashed _id` |
| **Replicas per Shard** | 3 | 1 primary + 2 secondary |
| **Mongos Routers** | 2 | Роутеры запросов |
| **Valkey** | 1 | Кэширование (Redis-совместимый) |
| **App Instances** | 1 | FastAPI приложение |

---

## 🔍 Проверка шардирования и репликации

### Проверка распределения данных по шардам

```bash
# Подключение к mongos1
docker exec -it mongos1 mongosh --port 27017

# В mongosh:
use somedb
db.helloDoc.getShardDistribution()
```

Пример вывода:
```
Shard shard1ReplSet/shard1-primary:27018,...
  50% data, 500 documents
  
Shard shard2ReplSet/shard2-primary:27018,...
  50% data, 500 documents
```

### Проверка репликации

```bash
# Подключение к primary шарда 1
docker exec -it shard1-primary mongosh --port 27018

# Проверка статуса replica set
rs.status()

# Проверка что данные реплицируются
db.helloDoc.count()
```

### Проверка кэша Valkey

```bash
# Подключение к Valkey
docker exec -it valkey valkey-cli -p 6379

# Проверка доступности
PING
# Ответ: PONG

# Просмотр ключей в кэше
KEYS *
```

---

## Описание директорий

### sharding-repl-cache/ (Основное решение)

Содержит полную реализацию заданий 2, 3 и 4:
- Шардирование MongoDB
- Репликация на каждом шарде
- Valkey для кэширования
- Автоматическая инициализация кластера

**Запуск:**
```bash
cd sharding-repl-cache
docker compose up -d
```

### mongo-sharding/ (Задание 1)

Базовое шардирование без репликации.

### mongo-sharding-repl/ (Задание 2)

Шардирование с репликацией, без кэша.

---

## Диаграммы (Draw.io)

Все диаграммы находятся в `docs/diagrams/`:

| Файл | Описание |
|------|----------|
| `task-1-1.drawio` | Базовая архитектура MongoDB |
| `task-1-2.drawio` | Шардирование |
| `task-1-3.drawio` | Шардирование + репликация + кэш |
| `task-1-4.drawio` | + API Gateway + Consul |
| `task-1-5.drawio` | + CDN в регионах |
| `task-5-1.drawio` | Read Preferences |
| `task-6-1.drawio` | Итоговая схема |
| `task-7-1.drawio` | Стратегии шардирования |
| `task-8-1.drawio` | Мониторинг горячих шардов |
| `task-10-1.drawio` | Миграция на Cassandra |

---

## Команды для диагностики

### Статус кластера

```bash
# Все контейнеры
docker compose ps -a

# Логи инициализации
docker compose logs mongo-init
docker compose logs config-init
```

### MongoDB команды

```bash
# Подключение к mongos
docker exec -it mongos1 mongosh --port 27017

# Список баз данных
show dbs

# Статус шардирования
sh.status()

# Статус кластера
db.adminCommand({ listShards: 1 })
```

### Valkey команды

```bash
# Подключение
docker exec -it valkey valkey-cli -p 6379

# Статистика
INFO

# Очистка кэша
FLUSHALL
```

---

## Перезапуск и очистка

### Полная пересборка

```bash
cd sharding-repl-cache
docker compose down -v  # Удалить volumes
docker compose up -d    # Пересоздать
```

### Перезапуск приложения

```bash
docker compose restart pymongo_api
```

---

## Доступные эндпоинты API

| Метод | Endpoint | Описание |
|-------|----------|----------|
| GET | `/` | Health check |
| GET | `/items/{item_id}` | Получить элемент |
| POST | `/items` | Создать элемент |
| GET | `/docs` | Swagger документация |

---

## Возможные проблемы

### Контейнер mongo-init не завершается

```bash
# Проверить логи
docker compose logs mongo-init

# Перезапустить
docker compose restart mongo-init
```

### Ошибка подключения к MongoDB

```bash
# Проверить что mongos запущен
docker compose ps mongos1

# Проверить логи
docker compose logs mongos1
```

### Port already in use

Если порты заняты, измените их в `compose.yaml`:
- `27017` → `27117` (mongos1)
- `8080` → `8081` (app)
- `17379` → `17380` (valkey)

---

## Дополнительная документация

- [Стратегии шардирования](docs/task7/sharding-strategy.md)
- [Устранение горячих шардов](docs/task8/hotspot-mitigation.md)
- [Read Preferences](docs/task9/read-preferences.md)
- [Миграция на Cassandra](docs/task10/cassandra-migration.md)
