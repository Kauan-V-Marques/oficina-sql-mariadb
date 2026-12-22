# Auto Repair Shop database (MariaDB)

![Tests](https://github.com/Kauan-V-Marques/oficina-sql-mariadb/actions/workflows/testes.yml/badge.svg)
![MariaDB](https://img.shields.io/badge/MariaDB-11.8-003545?logo=mariadb&logoColor=white)
![SQL](https://img.shields.io/badge/pure-SQL-4479A1)

A complete relational database for running an auto repair shop: customers, vehicles, work orders, a service catalog, parts inventory, management reports and an analytics layer ready to plug into Power BI.

The main idea is to keep the business rules **inside the database**. Even if a badly written application tries to save something wrong, MariaDB refuses it: stock never goes negative, a closed work order can't be edited and the order total is always right.

> Identifiers are in Portuguese (the domain language of the shop). The [data dictionary](docs/data-dictionary.md) gives the English meaning of every table, column and view.

## Highlights

- **Integrity in the engine**: 9 tables with foreign keys, `UNIQUE` and `CHECK` constraints (CPF, old and Mercosul plates, prices, stock, completion date consistency) and a stored generated column for the order total
- **14 triggers** for stock deduction and return, a stock ledger, automatic recalculation of totals and locking of closed orders
- **Stored procedures** for daily operations, with transactions and row locking where concurrency matters
- **Analytics layer**: a line-item fact view (star-schema friendly), RFM customer segmentation and a monthly stock balance rebuilt from the ledger
- **Window functions everywhere**: `RANK`, `ROW_NUMBER`, `NTILE`, `LAG`, running and moving sums, `PERCENTILE_CONT`, Pareto/ABC curve
- **86 automated tests written in SQL**, run against a real MariaDB 11.8 on every push

## Repository layout

| Path | Content |
|---|---|
| [`sql/01_tabelas.sql`](sql/01_tabelas.sql) | Tables, keys, constraints and indexes |
| [`sql/02_triggers.sql`](sql/02_triggers.sql) | Stock, ledger, totals and work-order lifecycle triggers |
| [`sql/03_procedures.sql`](sql/03_procedures.sql) | Open order, add/remove service and part, complete, cancel (transactional), stock purchase, and a function |
| [`sql/04_views.sql`](sql/04_views.sql) | Operational views (front desk, reorder list, monthly revenue, mechanics, vehicle history) and the analytics views |
| [`sql/05_dados_exemplo.sql`](sql/05_dados_exemplo.sql) | Synthetic sample data, January to October 2026 (24 work orders) |
| [`consultas/relatorios.sql`](consultas/relatorios.sql) | Management reports with CTEs and window functions |
| [`consultas/analises.sql`](consultas/analises.sql) | BI analyses: moving average, revenue mix, ABC curve, top-N per group, turnaround percentiles, RFM summary |
| [`testes/testes.sql`](testes/testes.sql) | Business rule tests, including every error path |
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

## Analytics layer

`vw_fato_itens_os` is a fact view at line-item grain (one row per service or part on a completed order) with the customer, vehicle and mechanic keys. Import it into Power BI together with the dimension tables to get a star schema with no extra modeling; the tests check that it reconciles to the cent with the orders' totals.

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

## How to run

**With Docker** (creates the database and loads the sample data; the healthcheck tells you when it's ready):

```bash
docker compose up -d --wait
docker exec -i oficina-mariadb mariadb -uroot -poficina -t < consultas/relatorios.sql
docker exec -i oficina-mariadb mariadb -uroot -poficina -t < consultas/analises.sql
docker exec -i oficina-mariadb mariadb -uroot -poficina < testes/testes.sql
```

Run the reports before the tests: the tests insert their own records (a test customer, vehicle and orders) into the database.

**With an existing MariaDB (10.11+):**

```bash
for f in sql/0*.sql; do mariadb -uroot -p < "$f"; done
mariadb -uroot -p < testes/testes.sql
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

On every push GitHub Actions starts a real MariaDB 11.8, builds the database, runs the reports and analyses on the clean sample data and then the 86 tests. The query output is published in the job summary and as a build artifact.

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
