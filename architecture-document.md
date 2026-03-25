# Архитектурный документ: «Мобильный мир» — шардирование, репликация, миграция

---

## Задание 7. Проектирование схем коллекций для шардирования данных

### 7.1. Коллекция `orders`

**Схема документа:**

```json
{
  "_id": ObjectId,
  "order_id": UUID,
  "user_id": ObjectId,
  "created_at": ISODate,
  "items": [
    {
      "product_id": ObjectId,
      "name": "Смартфон X",
      "quantity": 2,
      "price": 29990
    }
  ],
  "status": "pending" | "confirmed" | "shipped" | "delivered" | "cancelled",
  "total_amount": 59980,
  "geo_zone": "moscow"
}
```

**Выбор шард-ключа:** `{ "user_id": "hashed" }`

**Обоснование:**

- **Равномерное распределение**: хэширование `user_id` обеспечивает равномерное распределение данных по шардам, исключая «горячие» шарды.
- **Локальность данных**: все заказы одного пользователя попадают на один шард → запрос `db.orders.find({ user_id: ... })` выполняется как targeted query, без scatter-gather.
- **Кардинальность**: `user_id` имеет высокую кардинальность (уникален для каждого пользователя), что обеспечивает хорошее распределение.
- **Альтернатива** `{ "geo_zone": 1, "created_at": 1 }` (range) — даёт locality по геозоне, но создаёт «горячие» шарды при неравномерном распределении пользователей по регионам.

**Настройка шардирования:**

```javascript
sh.enableSharding("mobilniy_mir")
sh.shardCollection("mobilniy_mir.orders", { "user_id": "hashed" })
```

**Индексы:**

```javascript
db.orders.createIndex({ "user_id": 1, "created_at": -1 }) 
db.orders.createIndex({ "status": 1 })           
db.orders.createIndex({ "order_id": 1 }, { unique: true })  
```

---

### 7.2. Коллекция `products`

**Схема документа:**

```json
{
  "_id": ObjectId,
  "product_id": UUID,
  "name": "Смартфон X",
  "category": "electronics",
  "price": 29990,
  "stock": {
    "moscow": 50,
    "ekaterinburg": 30,
    "kaliningrad": 10
  },
  "attributes": {
    "color": "black",
    "size": "6.1 inch"
  }
}
```

**Выбор шард-ключа:** `{ "category": 1, "_id": 1 }` (составной range)

**Обоснование:**

- **Оптимизация запросов по категориям**: основная операция — поиск товаров по категории с фильтрацией по цене. Составной ключ `category + _id` делает эти запросы targeted (один шард для каждой категории).
- **Предотвращение «горячих» шардов**: добавление `_id` к ключу разбивает крупные категории (например, «Электроника» с 70% товаров) на несколько чанков, которые балансировщик распределит по шардам.
- **Монотонность**: `_id` содержит timestamp, что помогает MongoDB разбивать чанки внутри категории.
- **Альтернатива** `{ "_id": "hashed" }` — обеспечит идеальное распределение, но сделает запросы по категориям scatter-gather, что критично при 50k+ rps.

**Настройка шардирования:**

```javascript
sh.shardCollection("mobilniy_mir.products", { "category": 1, "_id": 1 })
```

**Индексы:**

```javascript
db.products.createIndex({ "category": 1, "price": 1 }) 
db.products.createIndex({ "product_id": 1 }, { unique: true })
db.products.createIndex({ "name": "text" })           
```

---

### 7.3. Коллекция `carts`

**Схема документа:**

```json
{
  "_id": ObjectId,
  "user_id": ObjectId | null,
  "session_id": "abc123",
  "items": [
    { "product_id": ObjectId, "quantity": 2 }
  ],
  "status": "active" | "ordered" | "abandoned",
  "created_at": ISODate,
  "updated_at": ISODate,
  "expires_at": ISODate
}
```

**Выбор шард-ключа:** `{ "user_id": "hashed" }`

**Обоснование:**

- **Привязка к пользователю**: основные операции — получение и модификация корзины конкретного пользователя (`{ user_id, status: "active" }`), поэтому данные одного пользователя должны быть на одном шарде.
- **Гостевые корзины**: для гостей `user_id = null`. Все гостевые корзины попадут на один шард по хэшу null, но поскольку они быстро мигрируют в пользовательские или удаляются по TTL, это не создаёт проблемы.
- **TTL**: поле `expires_at` используется для автоматической очистки старых корзин через TTL-индекс, что предотвращает неограниченный рост данных.
- **Слияние корзин**: операция merge (гостевая → пользовательская) может быть multi-shard, если корзины на разных шардах. Это допустимо, так как merge — редкая операция.

**Настройка шардирования:**

```javascript
sh.shardCollection("mobilniy_mir.carts", { "user_id": "hashed" })
```

**Индексы:**

```javascript
db.carts.createIndex({ "user_id": 1, "status": 1 })
db.carts.createIndex({ "session_id": 1, "status": 1 })
db.carts.createIndex({ "expires_at": 1 }, { expireAfterSeconds: 0 })
```

---

## Задание 8. Выявление и устранение «горячих» шардов

### 8.1. Метрики мониторинга

| Метрика | Источник | Порог/действие |
|---------|----------|----------------|
| **Количество чанков на шард** | `sh.status()` | Разница > 20% → дисбаланс |
| **opcounters (insert/query/update/delete)** | `db.serverStatus().opcounters` | Разница операций между шардами > 2x → горячий шард |
| **CPU/RAM/Disk IO на каждом шарде** | Системный мониторинг (Prometheus + node_exporter) | CPU > 80% на одном шарде при < 40% на других → горячая точка |
| **Средняя latency запросов по шардам** | `db.currentOp()`, slow query log | Latency на одном шарде > 3x от среднего |
| **Количество миграций чанков** | `sh.status()`, `config.changelog` | Если миграции не происходят при дисбалансе → проблема балансировщика |
| **Размер данных на шард** | `db.collection.getShardDistribution()` | Разница > 30% → неравномерный ключ |
| **Количество connections** | `db.serverStatus().connections` | Один шард получает > 60% соединений → всё идёт туда |

**Пример мониторинга через mongosh:**

```javascript
db.products.getShardDistribution()

sh.status()

db.adminCommand({ serverStatus: 1 }).opcounters

db.currentOp({ "secs_running": { "$gte": 5 } })
```

**Настройка алертов (пример для Prometheus + MongoDB Exporter):**

```yaml
- alert: MongoShardHotspot
  expr: |
    max(rate(mongodb_opcounters_total[5m])) /
    avg(rate(mongodb_opcounters_total[5m])) > 2
  for: 10m
  labels:
    severity: warning
  annotations:
    summary: "Горячий шард обнаружен — операции > 2x от среднего"
```

### 8.2. Механизмы перераспределения данных

#### Стратегия 1: Ручное разбиение чанков (split)

Если категория «Электроника» генерирует 70% нагрузки — значит один или несколько чанков слишком крупные.

```javascript
use config
db.chunks.find({ ns: "mobilniy_mir.products", shard: "shard1" }).sort({ min: 1 })

sh.splitAt("mobilniy_mir.products", { "category": "electronics", "_id": ObjectId("середина") })
```

#### Стратегия 2: Настройка балансировщика

```javascript
sh.startBalancer()

db.settings.updateOne(
  { _id: "balancer" },
  { $set: { activeWindow: { start: "02:00", stop: "06:00" } } },
  { upsert: true }
)
```

#### Стратегия 3: Зоны (Tag-Aware Sharding)

Если категория «Электроника» слишком велика — распределяем её принудительно по нескольким шардам с помощью зон:

```javascript
sh.addShardTag("shard1", "electronics_A")
sh.addShardTag("shard2", "electronics_B")
sh.addShardTag("shard1", "other")
sh.addShardTag("shard2", "other")

sh.addTagRange("mobilniy_mir.products",
  { "category": "electronics", "_id": MinKey },
  { "category": "electronics", "_id": ObjectId("50%_mark") },
  "electronics_A"
)
sh.addTagRange("mobilniy_mir.products",
  { "category": "electronics", "_id": ObjectId("50%_mark") },
  { "category": "electronics", "_id": MaxKey },
  "electronics_B"
)
```

#### Стратегия 4: Пересмотр шард-ключа

Если проблема системная — переход на `{ "category": 1, "_id": "hashed" }` или полностью `{ "_id": "hashed" }` с деградацией targeted queries.

---

## Задание 9. Настройка чтения с реплик и консистентность

### 9.1. Таблица операций чтения

| Коллекция | Операция | Источник | Read Preference | Допустимая задержка | Обоснование |
|-----------|----------|----------|-----------------|---------------------|-------------|
| **orders** | Создание заказа (read-modify-write) | PRIMARY | `primary` | 0 | Нужна строгая консистентность: при создании заказа читаем остатки и сразу списываем. Чтение со secondary может показать устаревшие остатки → overselling |
| **orders** | Отображение статуса текущего заказа | PRIMARY | `primary` | 0 | Пользователь ожидает актуальный статус сразу после оплаты. Задержка в 1-2 сек может вызвать повторную оплату или обращение в поддержку |
| **orders** | Просмотр истории заказов | SECONDARY | `secondaryPreferred` | 5 сек | Исторические данные меняются редко. Задержка в несколько секунд не влияет на UX |
| **products** | Описание товара (страница продукта) | SECONDARY | `secondaryPreferred` | 10 сек | Описание, цена, атрибуты меняются редко. Кеш обновляется раз в минуту. Допустима задержка |
| **products** | Поиск по категории + фильтр по цене | SECONDARY | `secondaryPreferred` | 10 сек | Каталог обновляется нечасто. Read-heavy нагрузку лучше распределить по secondary |
| **products** | Проверка остатков при добавлении в корзину | PRIMARY | `primary` | 0 | Критично: чтение устаревших остатков → продажа отсутствующего товара. Особенно в «чёрную пятницу» при быстром изменении остатков |
| **products** | Частые обновления остатков при покупках | PRIMARY | `primary` | 0 | Write операция — всегда на primary |
| **carts** | Получение активной корзины | PRIMARY | `primaryPreferred` | 0 | Пользователь ожидает видеть актуальное состояние корзины. При добавлении товара и немедленном refresh — should see latest state |
| **carts** | Добавление/удаление товара в корзине | PRIMARY | `primary` | 0 | Write операция |
| **carts** | Слияние гостевой корзины в пользовательскую | PRIMARY | `primary` | 0 | Транзакционная операция: чтение + запись должны быть консистентны, иначе возможна потеря товаров |
| **carts** | Отметка корзины как заказанной | PRIMARY | `primary` | 0 | Критичная бизнес-операция, связанная с созданием заказа |

### 9.2. Допустимая задержка репликации

| Сценарий | Макс. задержка | Обоснование |
|----------|----------------|-------------|
| Операции на PRIMARY | 0 | Чтение и запись на одном узле — всегда консистентно |
| История заказов (secondary) | ≤ 5 секунд | Пользователь просматривает старые заказы, минимальное влияние на UX |
| Каталог товаров (secondary) | ≤ 10 секунд | Описания, цены и категории меняются редко (раз в часы/дни) |
| Остатки на secondary | **Недопустимо** | Остатки — критичные данные с частыми обновлениями. Только primary |

### 9.3. Обоснование выбора

**Принципы:**

1. **Всё, что связано с деньгами и остатками — только PRIMARY.** Чтение устаревших данных может привести к overselling (продажа товара, которого нет на складе), двойным списаниям, или потере товаров из корзины.

2. **Read-heavy операции без требований к свежести — SECONDARY.** Каталог, описания товаров, история заказов — эти данные меняются редко, и небольшая задержка (5-10 сек) незаметна для пользователя. Перенос этих операций на secondary разгружает primary для критичных записей.

3. **«Чёрная пятница» ужесточает требования.** В обычном режиме остатки обновляются редко, и можно было бы читать со secondary. Но при 50k+ rps остатки меняются за миллисекунды → только primary.

**Конфигурация в MongoDB:**

```javascript
db.getMongo().setReadPref("primary")

db.products.find({ category: "electronics" }).readPref("secondaryPreferred", [{ maxStalenessSeconds: 10 }])

db.orders.find({ user_id: userId }).sort({ created_at: -1 }).readPref("secondaryPreferred", [{ maxStalenessSeconds: 5 }])
```

---

## Задание 10. Миграция на Cassandra

### 10.1. Определение критически важных данных

| Сущность | Критичность | Cassandra подходит? | Обоснование |
|----------|-------------|---------------------|-------------|
| **Заказы (orders)** | Высокая (целостность) | Частично | Высокая скорость записи — да. Но создание заказа требует транзакций (списание остатков + создание заказа) → Cassandra не поддерживает multi-partition транзакции. Решение: хранить историю заказов в Cassandra, а создание — через очередь (Kafka) |
| **Товары (products)** | Высокая (скорость чтения) | Нет | Требуется гибкий поиск по категориям, фильтрация по цене, текстовый поиск. Cassandra оптимизирована под point queries по partition key, а не аналитические фильтры. Лучше оставить в MongoDB или вынести поиск в Elasticsearch |
| **Корзины (carts)** | Средняя (скорость) | Да | Частые записи, короткоживущие данные, TTL — идеально для Cassandra. Простая модель доступа: get/put по user_id/session_id |
| **История заказов** | Средняя (масштаб) | Да | Append-only, read-heavy по user_id, огромные объёмы со временем. Cassandra отлично справляется с time-series данными |
| **Пользовательские сессии** | Низкая (целостность) | Да | Короткоживущие, key-value по session_id, TTL — классический use case для Cassandra |

**Вывод:** переносим в Cassandra: **корзины (carts)**, **историю заказов (order_history)**, **сессии (sessions)**. Товары и активные заказы остаются в MongoDB.

### 10.2. Концептуальная модель данных

#### Таблица `carts` — корзины пользователей

```sql
CREATE TABLE carts (
    user_id     UUID,
    session_id  TEXT,
    product_id  UUID,
    quantity    INT,
    added_at    TIMESTAMP,
    status      TEXT,      'abandoned'
    PRIMARY KEY ((user_id), product_id)
) WITH default_time_to_live = 86400
  AND compaction = { 'class': 'TimeWindowCompactionStrategy', 'compaction_window_unit': 'HOURS', 'compaction_window_size': 1 };
```

**Partition key:** `user_id`
- Все товары в корзине одного пользователя на одной партиции → один запрос для получения корзины.
- Высокая кардинальность (уникален для каждого пользователя) → нет горячих партиций.

**Clustering key:** `product_id`
- Позволяет добавлять/удалять конкретный товар: `DELETE FROM carts WHERE user_id = ? AND product_id = ?`

**Для гостевых корзин** (отдельная таблица — query-driven design):

```sql
CREATE TABLE guest_carts (
    session_id  TEXT,
    product_id  UUID,
    quantity    INT,
    added_at    TIMESTAMP,
    PRIMARY KEY ((session_id), product_id)
) WITH default_time_to_live = 3600;
```

#### Таблица `order_history` — история заказов

```sql
CREATE TABLE order_history (
    user_id      UUID,
    created_at   TIMESTAMP,
    order_id     UUID,
    items        LIST<FROZEN<order_item>>,
    status       TEXT,
    total_amount DECIMAL,
    geo_zone     TEXT,
    PRIMARY KEY ((user_id), created_at, order_id)
) WITH CLUSTERING ORDER BY (created_at DESC, order_id ASC);

CREATE TYPE order_item (
    product_id  UUID,
    name        TEXT,
    quantity    INT,
    price       DECIMAL
);
```

**Partition key:** `user_id`
- Вся история одного пользователя на одной партиции.
- Запрос `SELECT * FROM order_history WHERE user_id = ?` — single-partition read.

**Clustering keys:** `created_at DESC, order_id`
- Последние заказы первыми (DESC).
- `order_id` обеспечивает уникальность при одинаковом timestamp.

**Риск горячих партиций:**
- Активные покупатели (тысячи заказов) → крупная партиция. Решение: составной partition key `(user_id, year)` для разбиения по годам, если партиции станут слишком большими (> 100 MB).

```sql
CREATE TABLE order_history_bucketed (
    user_id      UUID,
    year_bucket  INT,
    created_at   TIMESTAMP,
    order_id     UUID,
    items        LIST<FROZEN<order_item>>,
    status       TEXT,
    total_amount DECIMAL,
    geo_zone     TEXT,
    PRIMARY KEY ((user_id, year_bucket), created_at, order_id)
) WITH CLUSTERING ORDER BY (created_at DESC, order_id ASC);
```

#### Таблица `sessions` — пользовательские сессии

```sql
CREATE TABLE sessions (
    session_id   TEXT,
    user_id      UUID,
    created_at   TIMESTAMP,
    last_active  TIMESTAMP,
    user_agent   TEXT,
    ip_address   TEXT,
    PRIMARY KEY ((session_id))
) WITH default_time_to_live = 1800;
```

**Partition key:** `session_id`
- Point query по session_id — идеальный use case для Cassandra.
- Равномерное распределение: UUID-based session_id.

### 10.3. Стратегии обеспечения целостности данных

#### Обзор стратегий

| Стратегия | Описание | Latency | Консистентность |
|-----------|----------|---------|-----------------|
| **Hinted Handoff** | Координатор сохраняет записи для недоступного узла и доставляет при восстановлении | Низкая (не блокирует запись) | Eventual |
| **Read Repair** | При чтении обнаруживается несогласованность и исправляется | Увеличивает latency чтения | При чтении |
| **Anti-Entropy Repair** | Фоновый процесс `nodetool repair` сравнивает данные через Merkle trees | Не влияет на online latency | Периодическая полная |

#### Выбор стратегий по сущностям

**Корзины (carts):**

| Стратегия | Применяем? | Обоснование |
|-----------|------------|-------------|
| Hinted Handoff | Да | Корзина — короткоживущие данные. Если узел упал, координатор сохранит hint и доставит при восстановлении. Потеря корзины допустима (пользователь добавит товар заново) |
| Read Repair | Да (dc_local) | Включаем `dclocal_read_repair_chance = 0.1` (10% запросов). Полный read repair не нужен — корзины недолговечны |
| Anti-Entropy Repair | Нет | Корзины живут < 24 часов (TTL). К моменту repair данные уже удалены. Overhead не оправдан |

**Consistency level:** `LOCAL_ONE` для записи и чтения. Корзина не критична для бизнеса — скорость важнее.

```
INSERT INTO carts (...) VALUES (...) USING TTL 86400;
-- CL = LOCAL_ONE
```

**История заказов (order_history):**

| Стратегия | Применяем? | Обоснование |
|-----------|------------|-------------|
| Hinted Handoff | Да | Append-only данные — hints гарантируют, что заказ будет доставлен на все реплики после восстановления узла |
| Read Repair | Да (полный) | `read_repair_chance = 0.2` (20%). Заказы — долгоживущие данные, важна полнота истории |
| Anti-Entropy Repair | Да | Запускаем `nodetool repair` раз в неделю. Важно: заказы — бизнес-данные, потеря недопустима |

**Consistency level:**
- Запись: `LOCAL_QUORUM` — гарантия, что заказ сохранён на большинстве реплик в DC.
- Чтение: `LOCAL_ONE` — для просмотра истории скорость важнее строгой консистентности.

```
-- Запись нового заказа в историю
INSERT INTO order_history (...) VALUES (...);
-- CL = LOCAL_QUORUM

-- Чтение истории заказов
SELECT * FROM order_history WHERE user_id = ?;
-- CL = LOCAL_ONE
```

**Сессии (sessions):**

| Стратегия | Применяем? | Обоснование |
|-----------|------------|-------------|
| Hinted Handoff | Да | Если узел недоступен — координатор сохранит hint. При восстановлении сессия будет доставлена (если TTL не истёк) |
| Read Repair | Нет | Сессии — ephemeral данные с TTL 30 мин. Overhead read repair не оправдан для данных, которые вот-вот удалятся |
| Anti-Entropy Repair | Нет | Аналогично корзинам — данные живут < 30 минут |

**Consistency level:** `LOCAL_ONE` для записи и чтения. Потеря сессии = пользователь перелогинится.

#### Компромиссы

```
                  Latency ←————————————→ Consistency

  sessions, carts (LOCAL_ONE)          order_history (LOCAL_QUORUM write)
  ←— Быстрее, менее надёжно           Медленнее, более надёжно —→
```

**Ключевой принцип:** чем ценнее данные и чем дольше они живут, тем строже consistency level и больше механизмов восстановления.

- **Сессии/корзины**: потеря допустима → минимальный overhead → `LOCAL_ONE` + Hinted Handoff.
- **История заказов**: потеря недопустима → `LOCAL_QUORUM` + все три механизма.
- **Товары (остаются в MongoDB)**: требуют гибких запросов и транзакций → Cassandra не подходит.

#### Рекомендуемая конфигурация репликации

```
-- 3 датацентра, RF=3 в каждом
CREATE KEYSPACE mobilniy_mir WITH replication = {
  'class': 'NetworkTopologyStrategy',
  'dc_moscow': 3,
  'dc_ekaterinburg': 3,
  'dc_kaliningrad': 3
};
```

Это обеспечивает:
- Отказоустойчивость: потеря одного DC не влияет на доступность.
- Геораспределённость: данные близко к пользователям.
- `LOCAL_QUORUM`: записи и чтения не покидают DC → низкая latency.
