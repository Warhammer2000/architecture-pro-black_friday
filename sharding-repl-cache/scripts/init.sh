#!/bin/bash

echo ">>> Инициализация config server replica set (3 ноды)..."
docker compose exec -T configSrv1 mongosh --port 27017 --quiet <<EOF
rs.initiate({
  _id: "config_server",
  configsvr: true,
  members: [
    { _id: 0, host: "configSrv1:27017" },
    { _id: 1, host: "configSrv2:27017" },
    { _id: 2, host: "configSrv3:27017" }
  ]
})
EOF
sleep 5

echo ">>> Инициализация shard1 replica set (3 ноды)..."
docker compose exec -T shard1-1 mongosh --port 27018 --quiet <<EOF
rs.initiate({
  _id: "shard1",
  members: [
    { _id: 0, host: "shard1-1:27018" },
    { _id: 1, host: "shard1-2:27018" },
    { _id: 2, host: "shard1-3:27018" }
  ]
})
EOF
sleep 3

echo ">>> Инициализация shard2 replica set (3 ноды)..."
docker compose exec -T shard2-1 mongosh --port 27019 --quiet <<EOF
rs.initiate({
  _id: "shard2",
  members: [
    { _id: 0, host: "shard2-1:27019" },
    { _id: 1, host: "shard2-2:27019" },
    { _id: 2, host: "shard2-3:27019" }
  ]
})
EOF
sleep 5

echo ">>> Добавление шардов в роутер..."
docker compose exec -T mongos_router mongosh --port 27017 --quiet <<EOF
sh.addShard("shard1/shard1-1:27018,shard1-2:27018,shard1-3:27018")
sh.addShard("shard2/shard2-1:27019,shard2-2:27019,shard2-3:27019")

sh.enableSharding("somedb")
sh.shardCollection("somedb.helloDoc", { "name": "hashed" })
EOF
sleep 3

echo ">>> Вставка тестовых данных (1000 документов)..."
docker compose exec -T mongos_router mongosh --port 27017 --quiet <<EOF
use somedb
for (var i = 0; i < 1000; i++) {
  db.helloDoc.insertOne({ age: i, name: "ly" + i })
}
print("Всего документов: " + db.helloDoc.countDocuments())
EOF

echo ">>> Проверка распределения данных по шардам..."
docker compose exec -T mongos_router mongosh --port 27017 --quiet <<EOF
use somedb
db.helloDoc.getShardDistribution()
EOF

echo ">>> Проверка статуса реплик shard1..."
docker compose exec -T shard1-1 mongosh --port 27018 --quiet <<EOF
rs.status().members.forEach(function(m) {
  print(m.name + " — " + m.stateStr)
})
EOF

echo ">>> Проверка статуса реплик shard2..."
docker compose exec -T shard2-1 mongosh --port 27019 --quiet <<EOF
rs.status().members.forEach(function(m) {
  print(m.name + " — " + m.stateStr)
})
EOF

echo ">>> Проверка Redis..."
docker compose exec -T redis redis-cli ping

echo ">>> Готово! Кеширование включено для эндпоинта /<collection_name>/users"
echo ">>> Первый вызов ~1сек, повторные <100мс"
