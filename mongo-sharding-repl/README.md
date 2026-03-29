# MongoDB Sharded Cluster
 
FastAPI-приложение на Python с шардированной MongoDB.
 
## Архитектура
 
- **2 config servers** — хранят метаданные кластера (replica set)
- **2 шарда** — данные распределены по `hashed _id`
- **4 реплики** - данные реплицируются на 2 реплики в каждом шарде
- **2 mongos** — роутеры запросов
- **mongo-init** — sidecar, инициализирует кластер и заполняет `somedb.helloDoc` 1000 документами
 
## Запуск
 
```bash
docker compose up -d
```
Ручной конфигурации не требуется, кластер конфигурируется и инициализируется с помощью sidecar контейнеров и скриптов расположенных в `/scripts`.

Посмотреть как распределились данные по шардам можно с помощью команд:


```bash
docker exec -it mongos1 mongosh --port 27017
use somedb
db.helloDoc.getShardDistribution()
```


API доступен на `http://localhost:8080`.