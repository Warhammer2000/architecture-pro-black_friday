# mongo-sharding-repl

MongoDB с шардированием (2 шарда) и репликацией (3 реплики на шард) + pymongo-api.

## Архитектура

- **configSrv1, configSrv2, configSrv3** — config server replica set (`config_server`)
- **shard1-1, shard1-2, shard1-3** — первый шард, replica set (`shard1`)
- **shard2-1, shard2-2, shard2-3** — второй шард, replica set (`shard2`)
- **mongos_router** — маршрутизатор запросов
- **pymongo_api** — API-приложение

Всего 12 контейнеров: 3 config + 6 shard + 1 mongos + 1 app + 1 network.

## Запуск

```bash
docker compose up -d
```

Дождитесь, пока все контейнеры запустятся:

```bash
docker compose ps
```

## Инициализация шардирования и репликации

Запустите скрипт инициализации:

```bash
bash scripts/init.sh
```

Скрипт выполнит следующие шаги:

1. Инициализирует config server replica set (3 ноды)
2. Инициализирует shard1 replica set (3 ноды)
3. Инициализирует shard2 replica set (3 ноды)
4. Добавит шарды в mongos router
5. Включит шардирование для БД `somedb`
6. Настроит шардирование коллекции `helloDoc` по полю `name` (hashed)
7. Вставит 1000 тестовых документов
8. Покажет распределение данных по шардам и статус реплик

## Проверка

Откройте в браузере: http://localhost:8080

Приложение отобразит:
- Тип топологии MongoDB (Sharded)
- Информацию о шардах
- Количество документов в коллекции

### Проверка количества документов по шардам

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

### Проверка статуса репликации

```bash
docker compose exec -T shard1-1 mongosh --port 27018 --quiet <<EOF
rs.status()
EOF

docker compose exec -T shard2-1 mongosh --port 27019 --quiet <<EOF
rs.status()
EOF
```

## Остановка

```bash
docker compose down -v
```
