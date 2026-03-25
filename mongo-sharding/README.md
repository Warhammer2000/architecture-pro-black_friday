# mongo-sharding

MongoDB с шардированием (2 шарда) + pymongo-api.

## Архитектура

- **configSrv** — config server (replica set `config_server`)
- **shard1** — первый шард (replica set `shard1`)
- **shard2** — второй шард (replica set `shard2`)
- **mongos_router** — маршрутизатор запросов
- **pymongo_api** — API-приложение

## Запуск

```bash
docker compose up -d
```

Дождитесь, пока все контейнеры запустятся:

```bash
docker compose ps
```

## Инициализация шардирования

Запустите скрипт инициализации:

```bash
bash scripts/init.sh
```

Скрипт выполнит следующие шаги:

1. Инициализирует replica set для config server
2. Инициализирует replica set для shard1
3. Инициализирует replica set для shard2
4. Добавит шарды в mongos router
5. Включит шардирование для БД `somedb`
6. Настроит шардирование коллекции `helloDoc` по полю `name` (hashed)
7. Вставит 1000 тестовых документов
8. Покажет распределение данных по шардам

## Проверка

Откройте в браузере: http://localhost:8080

Приложение отобразит:
- Тип топологии MongoDB (Sharded)
- Информацию о шардах
- Количество документов в коллекции

Проверка количества документов по шардам:

```bash
docker compose exec -T shard1 mongosh --port 27018 --quiet <<EOF
use somedb
db.helloDoc.countDocuments()
EOF

docker compose exec -T shard2 mongosh --port 27019 --quiet <<EOF
use somedb
db.helloDoc.countDocuments()
EOF
```

## Остановка

```bash
docker compose down -v
```
