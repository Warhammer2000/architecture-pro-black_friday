# Мобильный мир — MongoDB Sharding, Replication & Caching

Проектная работа: повышение отказоустойчивости и производительности онлайн-магазина.

## Структура проекта

| Директория | Описание |
|------------|----------|
| `mongo-sharding/` | Задание 2: шардирование (2 шарда) |
| `mongo-sharding-repl/` | Задание 3: шардирование + репликация (3 реплики на шард) |
| `sharding-repl-cache/` | Задание 4: шардирование + репликация + Redis-кеш |
| `task1.drawio` | Задания 1, 5, 6: архитектурные схемы (5 вариантов) |
| `architecture-document.md` | Задания 7–10: архитектурный документ |

## Быстрый старт (финальная версия — sharding-repl-cache)

### Требования

- Docker и Docker Compose
- Минимум 2 CPU и 4 ГБ ОЗУ

### Запуск

```bash
cd sharding-repl-cache
docker compose up -d
```

Дождитесь запуска всех контейнеров:

```bash
docker compose ps
```

### Инициализация кластера

```bash
bash scripts/init.sh
```

Скрипт автоматически:
1. Инициализирует config server replica set (3 ноды)
2. Инициализирует shard1 и shard2 replica set (по 3 ноды)
3. Добавляет шарды в mongos router
4. Настраивает шардирование коллекции `helloDoc` (hashed по `name`)
5. Вставляет 1000 тестовых документов
6. Проверяет распределение данных и статус реплик
7. Проверяет доступность Redis

### Проверка

**Основная информация о кластере:**

Откройте http://localhost:8080 — ответ в JSON:
- `mongo_topology_type: "Sharded"` — шардированный кластер
- `shards` — список шардов с их репликами
- `cache_enabled: true` — Redis-кеш активен
- `collections.helloDoc.documents_count` — общее количество документов (≥ 1000)

**Проверка кеширования:**

```bash
# Первый вызов (~1 секунда из-за искусственной задержки)
curl -w "\nВремя: %{time_total}с\n" http://localhost:8080/helloDoc/users

# Повторный вызов (< 100мс — данные из кеша)
curl -w "\nВремя: %{time_total}с\n" http://localhost:8080/helloDoc/users
```

**Проверка количества документов по шардам:**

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

**Проверка статуса репликации:**

```bash
docker compose exec -T shard1-1 mongosh --port 27018 --quiet <<EOF
rs.status()
EOF
```

**API-документация (Swagger):** http://localhost:8080/docs

### Остановка

```bash
docker compose down -v
```

## Архитектура финального решения

```
                    Redis (cache)
                      ↕
pymongo-api → mongos_router → Config Server RS (3 ноды)
                             → Shard1 RS (3 ноды)
                             → Shard2 RS (3 ноды)
```

Всего 13 контейнеров: 3 config + 6 shard + 1 mongos + 1 redis + 1 app + network.

## Используемые образы

- `kazhem/pymongo_api:1.0.0` — API-приложение
- `dh-mirror.gitverse.ru/mongo:latest` — MongoDB
- `redis:7-alpine` — Redis
