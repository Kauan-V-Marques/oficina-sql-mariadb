# Auto Repair Shop database (MariaDB)

![Tests](https://github.com/Kauan-V-Marques/oficina-sql-mariadb/actions/workflows/testes.yml/badge.svg)
![MariaDB](https://img.shields.io/badge/MariaDB-11.8-003545?logo=mariadb&logoColor=white)
![SQL](https://img.shields.io/badge/pure-SQL-4479A1)

A complete relational database for running an auto repair shop: customers, vehicles, work orders, a service catalog, parts inventory, management reports, and a separate **star-schema data mart** with slowly changing dimensions and an incremental, self-reconciling load, ready to plug into Power BI.

The main idea is to keep the business rules **inside the database**. Even if a badly written application tries to save something wrong, MariaDB refuses it: stock never goes negative, a closed work order can't be edited and the order total is always right.

> Identifiers are in Portuguese (the domain language of the shop). The [data dictionary](docs/data-dictionary.md) gives the English meaning of every table, column and view.

## Highlights

- **Integrity in the engine**: 9 tables with foreign keys, `UNIQUE` and `CHECK` constraints (CPF, old and Mercosul plates, prices, stock, completion date consistency) and a stored generated column for the order total
- **14 triggers** for stock deduction and return, a stock ledger, automatic recalculation of totals and locking of closed orders
- **Stored procedures** for daily operations, with transactions and row locking where concurrency matters
- **Analytics layer**: a line-item fact view (star-schema friendly), RFM customer segmentation and a monthly stock balance rebuilt from the ledger
- **Star-schema data mart** (`oficina_dw`): calendar with Brazilian holidays and business days, SCD type 1 and type 2 dimensions, a transactional fact, an accumulating snapshot and a monthly inventory snapshot, loaded by an incremental, idempotent, transactional procedure with a reconciliation quality gate and a run log
- **Governance**: JSON audit trail of every catalog, price, customer and mechanic change (who, when, before and after), a work-order status history, and role-based access control with four roles tested by logging in as each one
- **Monthly close**: a procedure that snapshots each month (revenue, orders, inventory value) and **locks the period**, so nothing can be back-dated into a closed month; months close in order and reopening needs an audited reason
- **Index benchmark with evidence**: 200k synthetic orders, rows read with and without each index measured from the handler counters, and a CI gate that fails if an index stops paying off
- **Window functions everywhere**: `RANK`, `ROW_NUMBER`, `NTILE`, `LAG`, running and moving sums, `PERCENTILE_CONT`, Pareto/ABC curve
- **211 automated tests** (86 business rules, 49 data mart, 41 audit/monthly close, 35 access control), run against a real MariaDB 11.8 on every push

## Repository layout

| Path | Content |
|---|---|
| [`sql/01_tabelas.sql`](sql/01_tabelas.sql) | Tables, keys, constraints and indexes |
| [`sql/02_triggers.sql`](sql/02_triggers.sql) | Stock, ledger, totals and work-order lifecycle triggers |
| [`sql/03_procedures.sql`](sql/03_procedures.sql) | Open order, add/remove service and part, complete, cancel (transactional), stock purchase, and a function |
| [`sql/04_views.sql`](sql/04_views.sql) | Operational views (front desk, reorder list, monthly revenue, mechanics, vehicle history) and the analytics views |
| [`sql/05_dados_exemplo.sql`](sql/05_dados_exemplo.sql) | Synthetic sample data, January to October 2026 (24 work orders) |
| [`sql/06_data_mart.sql`](sql/06_data_mart.sql) | Data mart `oficina_dw`: dimensions, facts, staging views and the load procedures |
| [`sql/07_auditoria.sql`](sql/07_auditoria.sql) | Audit trail (JSON before/after) and work-order status history |
| [`sql/08_fechamento_mensal.sql`](sql/08_fechamento_mensal.sql) | Monthly close, period lock and audited reopening |
| [`sql/09_seguranca.sql`](sql/09_seguranca.sql) | Roles and grants: `atendente`, `gestor`, `analista_bi`, `etl_dw` |
| [`benchmark/indices.sql`](benchmark/indices.sql) | Index benchmark on 200k synthetic orders with a regression gate |
| [`consultas/relatorios.sql`](consultas/relatorios.sql) | Management reports with CTEs and window functions |
| [`consultas/analises.sql`](consultas/analises.sql) | BI analyses: moving average, revenue mix, ABC curve, top-N per group, turnaround percentiles, RFM summary |
| [`consultas/analises_dw.sql`](consultas/analises_dw.sql) | Dashboard-style queries on the star schema: revenue per business day, category mix, inventory value trend, order pipeline, price history |
| [`testes/testes.sql`](testes/testes.sql) | Business rule tests, including every error path |
| [`testes/testes_dw.sql`](testes/testes_dw.sql) | Data mart tests: incremental load, idempotency, SCD 1/2, snapshots, calendar, quality gate |
| [`testes/testes_operacao.sql`](testes/testes_operacao.sql) | Audit trail, status history, monthly close, period lock and reopening |
| [`testes/testes_acesso.sh`](testes/testes_acesso.sh) | Logs in as a temporary user of each role and checks what it can and cannot do |
| [`docs/data-dictionary.md`](docs/data-dictionary.md) | Every table, column, view and routine explained |

## Data model

```mermaid
erDiagram
    clientes ||--o{ veiculos : owns
    veiculos ||--o{ ordens_servico : receives
    mecanicos ||--o{ ordens_servico : handles
    ordens_servico ||--o{ os_servicos : contains
    ordens_servico ||--o{ os_pecas : uses
    servicos ||--o{ os_servicos : "billed as"
    pecas ||--o{ os_pecas : "billed as"
    pecas ||--o{ movimentacoes_estoque : "moves in ledger"
    ordens_servico |o--o{ movimentacoes_estoque : originates

    clientes {
        int id PK
        varchar nome
        char cpf UK
        varchar telefone
        varchar email
        datetime criado_em
    }
    veiculos {
        int id PK
        int cliente_id FK
        char placa UK
        varchar marca
        varchar modelo
        smallint ano
    }
    mecanicos {
        int id PK
        varchar nome
        varchar especialidade
        boolean ativo
    }
    servicos {
        int id PK
        varchar descricao UK
        decimal preco
        smallint tempo_estimado_min
    }
    pecas {
        int id PK
        varchar codigo UK
        varchar descricao
        decimal preco
        int estoque
        int estoque_minimo
    }
    ordens_servico {
        int id PK
        int veiculo_id FK
        int mecanico_id FK
        enum status
        int km_entrada
        varchar observacoes
        datetime aberta_em
        datetime concluida_em
        decimal valor_servicos
        decimal valor_pecas
        decimal valor_total "generated"
    }
    os_servicos {
        int os_id PK,FK
        int servico_id PK,FK
        smallint quantidade
        decimal preco_unitario
    }
    os_pecas {
        int os_id PK,FK
        int peca_id PK,FK
        smallint quantidade
        decimal preco_unitario
    }
    movimentacoes_estoque {
        bigint id PK
        int peca_id FK
        enum tipo
        int quantidade
        int os_id FK
        datetime criado_em
    }
```

Work order lifecycle:

```mermaid
stateDiagram-v2
    [*] --> aberta: sp_abrir_os
    aberta --> em_andamento: first service or part added
    aberta --> cancelada: sp_cancelar_os
    em_andamento --> concluida: sp_concluir_os (needs a service)
    em_andamento --> cancelada: sp_cancelar_os (parts return to stock)
    concluida --> [*]
    cancelada --> [*]
```

## Business rules enforced by the database

- A part added to an order **leaves stock**; if it is removed, its quantity is reduced or the order is cancelled, it **comes back**
- An order can't use more parts than there are in stock, and every quantity must be positive
- Every stock in/out is recorded in `movimentacoes_estoque`
- Labor, parts and order totals are **recalculated automatically**; items keep the price of the day, so catalog changes don't rewrite past orders
- The first item moves the order from `aberta` (open) to `em_andamento` (in progress)
- An order can only be completed with at least one service; the completion date is filled in automatically and only completed orders have one
- Completed or cancelled orders are **immutable**: no new items, no status change, no field edits
- Orders are never deleted, only cancelled (history is preserved)
- A vehicle can't have two open orders (enforced with a row lock, safe under concurrency) nor an odometer lower than its last visit
- Nothing can be dated inside a closed month: orders can't be opened or completed there and stock movements can't be created, edited or moved into it
- Every price, catalog, customer and mechanic change is audited with the user who made it

## Analytics layer

`vw_fato_itens_os` is a fact view at line-item grain (one row per service or part on a completed order) with the customer, vehicle and mechanic keys. It is handy for quick ad hoc analysis; for dashboards use the [data mart](#data-mart-star-schema), which adds history (SCD type 2), a calendar and snapshots. The tests check that both reconcile to the cent with the orders' totals.

ABC curve of parts revenue (from `consultas/analises.sql`):

```sql
WITH receita AS (
    SELECT item, SUM(valor) AS receita
      FROM vw_fato_itens_os
     WHERE tipo_item = 'peca'
     GROUP BY item_id, item
)
SELECT item, receita,
       ROUND(100 * SUM(receita) OVER (ORDER BY receita DESC, item ROWS UNBOUNDED PRECEDING)
                 / SUM(receita) OVER (), 1) AS pct_acumulado
  FROM receita;
```

```text
+------------------------------------+---------+---------------+--------+
| item                               | receita | pct_acumulado | classe |
+------------------------------------+---------+---------------+--------+
| Pneu 175/70 R14                    | 3199.20 |          33.0 | A      |
| Oleo 5W30 sintetico (1 L)          | 1811.70 |          51.7 | A      |
| Amortecedor dianteiro              | 1319.60 |          65.3 | A      |
| Bateria 60 Ah                      |  979.80 |          75.4 | A      |
| Pastilha de freio dianteira (jogo) |  569.70 |          81.3 | A      |
| Disco de freio dianteiro           |  479.80 |          86.3 | B      |
...
```

Monthly revenue with running total and month-over-month change (`consultas/relatorios.sql`):

```text
+---------+-------------+-----------+--------------+
| mes     | faturamento | acumulado | variacao_pct |
+---------+-------------+-----------+--------------+
| 2026-01 |     1375.20 |   1375.20 |         NULL |
| 2026-02 |     1536.80 |   2912.00 |         11.8 |
| 2026-03 |     1543.70 |   4455.70 |          0.4 |
| 2026-04 |     2234.90 |   6690.60 |         44.8 |
| 2026-05 |     3017.80 |   9708.40 |         35.0 |
```

Other queries cover the customer ranking, best-selling services, days of stock left per part, lapsed customers for a service campaign, average km between oil changes, median and P90 turnaround per mechanic, the main service of each mechanic and months in which a part fell below its reorder point.

## Data mart (star schema)

`sql/06_data_mart.sql` builds a second database, `oficina_dw`, modeled the Kimball way and loaded from the operational one. BI tools read the data mart, never the transactional tables.

```mermaid
erDiagram
    dim_data ||--o{ fato_itens_os : "completed on"
    dim_cliente ||--o{ fato_itens_os : ""
    dim_veiculo ||--o{ fato_itens_os : ""
    dim_mecanico ||--o{ fato_itens_os : "version at opening"
    dim_item ||--o{ fato_itens_os : "version at completion"
    dim_data ||--o{ fato_ordens : "opened / completed on"
    dim_cliente ||--o{ fato_ordens : ""
    dim_veiculo ||--o{ fato_ordens : ""
    dim_mecanico ||--o{ fato_ordens : ""
    dim_data ||--o{ fato_estoque_mensal : "month end"
    dim_item ||--o{ fato_estoque_mensal : ""
```

| Table | Kind | Notes |
|---|---|---|
| `dim_data` | calendar | One row per day, `AAAAMMDD` key, month/quarter/weekday names, national holidays, business-day and month-end flags. Extended automatically on every load |
| `dim_cliente` | SCD type 1 | Overwritten on change. The CPF arrives **masked** (`***.***.***-01`) so analysts never see personal data |
| `dim_veiculo` | SCD type 1 | Plate standard (old or Mercosul) derived on load |
| `dim_mecanico` | SCD type 2 | Every change of specialty or status closes the current version and opens a new one (half-open validity interval, change detection by SHA-256 hash) |
| `dim_item` | SCD type 2 | Services and parts in one dimension, with a category derived from the SKU prefix and the **list price history** |
| `fato_itens_os` | transaction fact | Line-item grain, completed orders only, joined to the dimension versions valid at the time |
| `fato_ordens` | accumulating snapshot | One row per order in any status, updated as it moves through the lifecycle (completion date, hours to complete) |
| `fato_estoque_mensal` | periodic snapshot | Balance, inflows, outflows and value of every part at every month end |

How the load (`CALL oficina_dw.sp_carregar_dw();`) works:

- **Incremental**: completed orders are immutable (a trigger guarantees it), so only orders that are not in the fact yet are inserted. Orders completed with a back-dated timestamp are still picked up, which a timestamp watermark would miss
- **Idempotent**: running it twice changes nothing; the second run inserts zero rows and creates zero versions
- **Transactional with a quality gate**: dimensions and facts are loaded in one transaction, and it only commits if the data mart revenue reconciles to the cent with the source and every order is in the snapshot. Otherwise everything is rolled back
- **Observable**: every run is logged in `etl_execucoes` (status, new versions, rows inserted, duration, error message), and the log survives a rollback

Revenue per business day, which normalizes months with more holidays (`consultas/analises_dw.sql`):

```text
+---------+------------+---------+----------------------+
| ano_mes | dias_uteis | receita | receita_por_dia_util |
+---------+------------+---------+----------------------+
| 2026-01 |         21 | 1375.20 |                65.49 |
| 2026-02 |         20 | 1536.80 |                76.84 |
| 2026-03 |         22 | 1543.70 |                70.17 |
| 2026-04 |         21 | 2234.90 |               106.42 |
| 2026-05 |         20 | 3017.80 |               150.89 |
...
```

## Operations and governance

**Audit trail.** Triggers write every change to prices, the service catalog, customers and mechanics to `auditoria`, with the old and new values as JSON and the user who made it. `USER()` is used instead of `CURRENT_USER()`, so even a change made through a `SQL SECURITY DEFINER` procedure is attributed to the person who called it. Stock quantity changes are left out on purpose: they already have their own ledger. `vw_historico_precos` turns the trail into a price history with the percentage of each increase, and `os_status_historico` records every work-order transition (the sample orders get a reconstructed history).

**Monthly close.** `CALL sp_fechar_mes('2026-09');` stores the official numbers of the month (revenue split into labor and parts, completed and cancelled orders, average ticket, inventory units and value at month end) and locks the period:

- the month must be over, the previous month must be closed, and no order opened up to the end of the month can still be open
- after closing, triggers refuse an order opened or completed with a date in the closed period and any stock movement dated, edited or moved into it (one of them uses `FOLLOWS` to run after the trigger that fills in the completion date)
- `sp_reabrir_mes` only reopens the last closed month and requires a reason, which goes to the audit trail
- `vw_fechamentos` compares each closed month with the live data; a difference other than zero would mean the lock failed (the tests check it is zero)

The sample history comes closed from January to September 2026; October still has open orders, so it can't be closed yet.

**Role-based access.** Four roles, each with the least privilege it needs:

| Role | Can | Cannot |
|---|---|---|
| `atendente` (front desk) | Register customers and vehicles, update contact details, run the whole work-order flow through the procedures | Write to orders or items directly, change a CPF (column-level grant) or a price, read the data mart or the stock ledger |
| `gestor` (manager) | Read everything, change prices and reorder points, register purchases, close months, trigger the data mart load | Rename catalog items, edit stock without a movement, delete the ledger or the audit trail |
| `analista_bi` (BI analyst) | Read the star schema and the official monthly close | See the operational tables, so no CPF; write anything; run the load |
| `etl_dw` (load job) | Run `sp_carregar_dw` | Read any data |

Because the procedures run with the definer's rights, the front desk never needs write access to the tables: the only way to touch an order is through code that validates the rules. `testes/testes_acesso.sh` creates a temporary user for each role, logs in with it and checks both sides of the table above, then removes the users.

## Index benchmark

`benchmark/indices.sql` copies the structure of `ordens_servico` (same indexes) into a scratch database, generates 200k deterministic synthetic orders with the MariaDB `Sequence` engine and runs each typical query twice, ignoring and forcing the index that serves it. Rows read come from the session `Handler_read_*` counters, which unlike time do not depend on the machine. It also checks that both runs return the same result, and fails the build if any index stops cutting the rows read by at least 4x.

```text
+-------------------------------------+----------------------------------+-------------------------+-------------------------+-----------+
| consulta                            | indice                           | linhas_lidas_sem_indice | linhas_lidas_com_indice | reducao_x |
+-------------------------------------+----------------------------------+-------------------------+-------------------------+-----------+
| historico de um veiculo             | idx_os_veiculo_status            |                  200001 |                      41 |      4878 |
| receita de um mecanico no trimestre | idx_os_mecanico_status_conclusao |                  200001 |                    2859 |        70 |
| faturamento de um mes               | idx_os_concluida_em              |                  200001 |                    8028 |        25 |
| fila do balcao (OS em aberto)       | idx_os_status                    |                  200001 |                    8002 |        25 |
+-------------------------------------+----------------------------------+-------------------------+-------------------------+-----------+
```

The composite index `(mecanico_id, status, concluida_em)` was added because of this benchmark: it serves the per-mechanic productivity queries and also backs the foreign key, so it costs no extra index.

## How to run

**With Docker** (creates the database and loads the sample data; the healthcheck tells you when it's ready):

```bash
docker compose up -d --wait
docker exec -i oficina-mariadb mariadb -uroot -poficina -t < consultas/relatorios.sql
docker exec -i oficina-mariadb mariadb -uroot -poficina -t < consultas/analises.sql
docker exec -i oficina-mariadb mariadb -uroot -poficina -t < consultas/analises_dw.sql
docker exec -i oficina-mariadb mariadb -uroot -poficina < testes/testes.sql
docker exec -i oficina-mariadb mariadb -uroot -poficina < testes/testes_dw.sql
docker exec -i oficina-mariadb mariadb -uroot -poficina < testes/testes_operacao.sql
DB_CLIENT="docker exec -i oficina-mariadb mariadb" DB_ROOT_ARGS="-uroot -poficina" testes/testes_acesso.sh
docker exec -i oficina-mariadb mariadb -uroot -poficina -t < benchmark/indices.sql
```

Run the reports before the tests: the tests insert their own records (a test customer, vehicle and orders) into the database.

**With an existing MariaDB (10.11+):**

```bash
for f in sql/0*.sql; do mariadb -uroot -p < "$f"; done
mariadb -uroot -p < testes/testes.sql
mariadb -uroot -p < testes/testes_dw.sql
mariadb -uroot -p < testes/testes_operacao.sql
DB_ROOT_ARGS="-uroot -p<password>" testes/testes_acesso.sh
```

Serving a customer with the procedures:

```sql
CALL sp_abrir_os('FRT-2A31', 4, 75000, 'Noise in the suspension', @os);
CALL sp_adicionar_servico(@os, 8, 1);   -- replace shock absorbers
CALL sp_adicionar_peca(@os, 10, 2);     -- 2 front shock absorbers (stock is deducted)
CALL sp_concluir_os(@os);
SELECT * FROM vw_ordens_detalhadas WHERE os_id = @os;
```

## Tests

On every push GitHub Actions starts a real MariaDB 11.8, builds both databases, runs the reports and analyses on the clean sample data, then the 86 business rule tests, the 49 data mart tests (which load the orders created by the first suite, reprice a part and change a mechanic to exercise the SCD type 2 logic), the 41 audit and monthly close tests, the 35 access control tests and the index benchmark. The query output is published in the job summary and as a build artifact.

Tests are plain SQL: `assert_igual` compares an expected value and `assert_erro` runs a statement that **must** fail with a given message, so every rule is checked on both the happy path and the error path (for example, that the database refuses a part without enough stock, or an edit to a completed order).

```text
ok  peca usada sai do estoque
ok  bloqueia peca sem estoque suficiente
ok  reduzir a quantidade devolve a diferenca ao estoque
ok  OS concluida nao tem a quilometragem alterada
ok  fato de itens reconcilia com o faturamento das OS concluidas
...
Todos os 86 testes passaram
```

## License

[MIT](LICENSE). All data in this repository is synthetic.
