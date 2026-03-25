# sharding-repl-cache

MongoDB с шардированием, репликацией и Redis-кешированием + pymongo-api.

## Архитектура

- **configSrv1, configSrv2, configSrv3** — config server replica set (`config_server`)
- **shard1-1, shard1-2, shard1-3** — первый шард, replica set (`shard1`)
- **shard2-1, shard2-2, shard2-3** — второй шард, replica set (`shard2`)
- **mongos_router** — маршрутизатор запросов
- **redis** — кеш для ускорения повторных запросов
- **pymongo_api** — API-приложение

## Запуск

```bash
docker compose up -d
```

Дождитесь, пока все контейнеры запустятся:

```bash
docker compose ps
```

## Инициализация

Запустите скрипт инициализации:

```bash
bash scripts/init.sh
```

Скрипт выполнит:

1. Инициализацию config server replica set (3 ноды)
2. Инициализацию shard1 replica set (3 ноды)
3. Инициализацию shard2 replica set (3 ноды)
4. Добавление шардов в mongos router
5. Настройку шардирования коллекции `helloDoc` (hashed по `name`)
6. Вставку 1000 тестовых документов
7. Проверку распределения данных и статуса реплик
8. Проверку доступности Redis

## Проверка

### Основная информация

Откройте в браузере: http://localhost:8080

В ответе будут:
- `mongo_topology_type: "Sharded"` — шардированный кластер
- `shards` — список шардов с репликами
- `cache_enabled: true` — Redis-кеш активен
- `collections` — количество документов

### Проверка кеширования

Кеширование работает для эндпоинта `/<collection_name>/users`.

Первый вызов:
```bash
curl -w "\nВремя: %{time_total}с\n" http://localhost:8080/helloDoc/users
```

Повторный вызов (должен быть < 100мс):
```bash
curl -w "\nВремя: %{time_total}с\n" http://localhost:8080/helloDoc/users
```

### Проверка шардов

```bash
docker compose exec -T shard1-1 mongosh --port 27018 --quiet <<EOF
use somedb
db.helloDoc.countDocuments()
EOF

docker compose exec -T shard2-1 mongosh --port 27019 --quiet <<EOF
use somedb
db.helloDoc.countDocuments()
EOF
```

### Проверка реплик

```bash
docker compose exec -T shard1-1 mongosh --port 27018 --quiet <<EOF
rs.status()
EOF
```

## Остановка

```bash
docker compose down -v
```
