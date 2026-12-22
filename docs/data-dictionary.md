# Data dictionary

Database `oficina` (MariaDB 11.8, `utf8mb4_unicode_ci`, InnoDB). Identifiers are kept in Portuguese, as in the schema; this page gives the English meaning of every table, column and view.

Conventions: `PK` primary key, `FK` foreign key, `UK` unique, `CK` check constraint. Money columns are `DECIMAL(10,2)` in BRL.

## Tables

### `clientes` (customers)

| Column | Type | Null | Rules | Description |
|---|---|---|---|---|
| `id` | INT UNSIGNED | no | PK, auto increment | Customer id |
| `nome` | VARCHAR(120) | no | indexed | Full name |
| `cpf` | CHAR(11) | no | UK, CK 11 digits | Brazilian taxpayer id, digits only |
| `telefone` | VARCHAR(20) | yes | | Phone |
| `email` | VARCHAR(120) | yes | CK `user@domain.tld` | E-mail |
| `criado_em` | DATETIME | no | default now | Registration timestamp |

### `veiculos` (vehicles)

| Column | Type | Null | Rules | Description |
|---|---|---|---|---|
| `id` | INT UNSIGNED | no | PK | Vehicle id |
| `cliente_id` | INT UNSIGNED | no | FK → `clientes.id` | Owner |
| `placa` | CHAR(7) | no | UK, CK old (`ABC1234`) or Mercosul (`ABC1D23`) format | License plate, no hyphen |
| `marca` | VARCHAR(40) | no | | Make |
| `modelo` | VARCHAR(60) | no | | Model |
| `ano` | SMALLINT UNSIGNED | no | CK 1950–2100 | Model year |

### `mecanicos` (mechanics)

| Column | Type | Null | Rules | Description |
|---|---|---|---|---|
| `id` | INT UNSIGNED | no | PK | Mechanic id |
| `nome` | VARCHAR(120) | no | | Name |
| `especialidade` | VARCHAR(60) | no | | Specialty (engine, brakes, electrical...) |
| `ativo` | BOOLEAN | no | default true | Inactive mechanics cannot receive new work orders |

### `servicos` (service catalog)

| Column | Type | Null | Rules | Description |
|---|---|---|---|---|
| `id` | INT UNSIGNED | no | PK | Service id |
| `descricao` | VARCHAR(120) | no | UK | Service name |
| `preco` | DECIMAL(10,2) | no | CK ≥ 0 | Current list price |
| `tempo_estimado_min` | SMALLINT UNSIGNED | no | CK > 0 | Estimated labor time, minutes |

### `pecas` (parts / inventory)

| Column | Type | Null | Rules | Description |
|---|---|---|---|---|
| `id` | INT UNSIGNED | no | PK | Part id |
| `codigo` | VARCHAR(20) | no | UK | SKU |
| `descricao` | VARCHAR(120) | no | | Description |
| `preco` | DECIMAL(10,2) | no | CK ≥ 0 | Current selling price |
| `estoque` | INT | no | CK ≥ 0 | Quantity on hand (maintained by triggers) |
| `estoque_minimo` | INT | no | CK ≥ 0 | Reorder point |

### `ordens_servico` (work orders)

| Column | Type | Null | Rules | Description |
|---|---|---|---|---|
| `id` | INT UNSIGNED | no | PK | Work order id |
| `veiculo_id` | INT UNSIGNED | no | FK → `veiculos.id` | Vehicle being serviced |
| `mecanico_id` | INT UNSIGNED | no | FK → `mecanicos.id` | Responsible mechanic |
| `status` | ENUM | no | `aberta` → `em_andamento` → `concluida` / `cancelada` | Open, in progress, completed, cancelled |
| `km_entrada` | INT UNSIGNED | no | never lower than the last visit | Odometer at check-in |
| `observacoes` | VARCHAR(500) | yes | | Customer complaint / notes |
| `aberta_em` | DATETIME | no | default now, indexed | Opened at |
| `concluida_em` | DATETIME | yes | CK ≥ `aberta_em`; CK set only when completed | Completed at (filled by trigger) |
| `valor_servicos` | DECIMAL(10,2) | no | maintained by triggers | Labor subtotal |
| `valor_pecas` | DECIMAL(10,2) | no | maintained by triggers | Parts subtotal |
| `valor_total` | DECIMAL(10,2) | no | generated column, stored | `valor_servicos + valor_pecas` |

Indexes: `(veiculo_id, status)`, `status`, `aberta_em`, `concluida_em`. Completed and cancelled orders are immutable and orders are never deleted.

### `os_servicos` (services on a work order)

| Column | Type | Null | Rules | Description |
|---|---|---|---|---|
| `os_id` | INT UNSIGNED | no | PK, FK → `ordens_servico.id` | Work order |
| `servico_id` | INT UNSIGNED | no | PK, FK → `servicos.id` | Service |
| `quantidade` | SMALLINT UNSIGNED | no | CK > 0 | Quantity |
| `preco_unitario` | DECIMAL(10,2) | no | | Price snapshot at the moment it was added |

### `os_pecas` (parts on a work order)

| Column | Type | Null | Rules | Description |
|---|---|---|---|---|
| `os_id` | INT UNSIGNED | no | PK, FK → `ordens_servico.id` | Work order |
| `peca_id` | INT UNSIGNED | no | PK, FK → `pecas.id` | Part |
| `quantidade` | SMALLINT UNSIGNED | no | CK > 0, ≤ stock | Quantity (deducted from stock) |
| `preco_unitario` | DECIMAL(10,2) | no | | Price snapshot |

### `movimentacoes_estoque` (stock ledger)

| Column | Type | Null | Rules | Description |
|---|---|---|---|---|
| `id` | BIGINT UNSIGNED | no | PK | Movement id |
| `peca_id` | INT UNSIGNED | no | FK → `pecas.id` | Part |
| `tipo` | ENUM | no | `entrada` / `saida` | In (purchase, return) or out (used on an order) |
| `quantidade` | INT | no | CK > 0 | Quantity moved |
| `os_id` | INT UNSIGNED | yes | FK → `ordens_servico.id` | Originating order; NULL for purchases |
| `criado_em` | DATETIME | no | indexed with `peca_id` | Movement timestamp |

## Views

| View | Grain | Purpose |
|---|---|---|
| `vw_ordens_detalhadas` | work order | Order with customer, vehicle and mechanic in one row |
| `vw_ordens_em_aberto` | open work order | Front-desk queue with days open and partial value |
| `vw_pecas_para_repor` | part | Parts at or below the reorder point, with a suggested purchase quantity |
| `vw_faturamento_mensal` | month | Revenue, labor, parts, order count and average ticket (completed orders) |
| `vw_desempenho_mecanicos` | mechanic | Completed orders, revenue and average hours per order |
| `vw_historico_veiculos` | vehicle | Visits, last odometer, last visit and total spent |
| `vw_fato_itens_os` | order line item | **Fact table** for BI: one row per service or part on a completed order, with customer, vehicle and mechanic keys, quantity, unit price and value |
| `vw_estoque_mensal` | part × month | Inflows, outflows and end-of-month balance rebuilt from the ledger with window functions |
| `vw_clientes_rfm` | customer | Recency, frequency and monetary value, NTILE scores and a segment (`fiel`, `regular`, `em risco`, `inativo`) |

For dashboards, prefer the `oficina_dw` data mart described below: it already has surrogate keys, a calendar and history.

## Stored routines

| Routine | Description |
|---|---|
| `sp_abrir_os(placa, mecanico, km, obs, OUT os)` | Opens an order (transaction + vehicle row lock) |
| `sp_adicionar_servico(os, servico, qtd)` / `sp_remover_servico(os, servico)` | Adds or removes labor |
| `sp_adicionar_peca(os, peca, qtd)` / `sp_remover_peca(os, peca)` | Adds or removes parts (stock follows) |
| `sp_concluir_os(os)` | Completes an order (needs at least one service) |
| `sp_cancelar_os(os)` | Cancels an order and returns its parts to stock, in one transaction |
| `sp_entrada_estoque(peca, qtd)` | Registers a purchase |
| `fn_dias_sem_visita(cliente)` | Days since the customer's last visit |

## Data mart `oficina_dw`

Built by `sql/06_data_mart.sql` and loaded by `CALL oficina_dw.sp_carregar_dw();`. Surrogate keys (`*_key`) are generated in the data mart; natural keys (`*_id`) point back to the `oficina` database. SCD type 2 validity intervals are half-open: a version is valid for `valido_de <= t < valido_ate`, the current version has `valido_ate = 9999-12-31` and `atual = TRUE`, and the first version of each member is valid from `1900-01-01` so historical facts always find one.

### Dimensions

| Table | Key | Columns | Notes |
|---|---|---|---|
| `dim_data` (calendar) | `data_key` (`AAAAMMDD`) | `data`, `ano`, `trimestre`, `mes`, `nome_mes`, `ano_mes`, `dia`, `dia_semana` (ISO, 1 = Monday), `nome_dia`, `fim_de_semana`, `feriado`, `dia_util`, `fim_do_mes` | Fixed national holidays; generated with a recursive CTE by `sp_gerar_calendario` |
| `dim_cliente` (customer, SCD 1) | `cliente_key` | `cliente_id`, `nome`, `cpf_mascarado`, `dominio_email`, `cliente_desde`, `atualizado_em` | CPF is masked to the last two digits; only the e-mail domain is kept |
| `dim_veiculo` (vehicle, SCD 1) | `veiculo_key` | `veiculo_id`, `placa`, `marca`, `modelo`, `ano_modelo`, `padrao_placa` (`antigo` / `mercosul`), `cliente_id`, `atualizado_em` | |
| `dim_mecanico` (mechanic, SCD 2) | `mecanico_key` | `mecanico_id`, `nome`, `especialidade`, `ativo`, `hash_atributos`, `valido_de`, `valido_ate`, `atual` | New version when name, specialty or status changes |
| `dim_item` (service or part, SCD 2) | `item_key` | `tipo_item`, `item_id`, `codigo` (`SRV-nnn` for services), `descricao`, `categoria`, `preco_lista`, `hash_atributos`, `valido_de`, `valido_ate`, `atual` | New version on any price or description change; `categoria` is derived from the SKU prefix |

### Facts

| Table | Grain | Keys | Measures |
|---|---|---|---|
| `fato_itens_os` (transaction) | service or part on a completed order | PK (`os_id`, `tipo_item`, `item_id`); `data_key` (completion), `cliente_key`, `veiculo_key`, `mecanico_key` (version at opening), `item_key` (version at completion) | `quantidade`, `preco_unitario`, `valor` |
| `fato_ordens` (accumulating snapshot) | work order, any status | PK `os_id`; `data_abertura_key`, `data_conclusao_key`, `cliente_key`, `veiculo_key`, `mecanico_key` | `status`, `km_entrada`, `qtd_servicos`, `qtd_pecas`, `valor_servicos`, `valor_pecas`, `valor_total`, `horas_ate_conclusao` |
| `fato_estoque_mensal` (periodic snapshot) | part × month end | PK (`mes_key`, `peca_id`); `item_key` (current version) | `entradas`, `saidas`, `saldo_fim`, `valor_estoque` (balance × list price), `abaixo_minimo` |

### Load control and routines

| Object | Description |
|---|---|
| `etl_execucoes` | One row per load: start/end, status (`executando`, `sucesso`, `erro`), new dimension versions, fact rows inserted, orders in the snapshot, months in the inventory snapshot, error message |
| `stg_mecanicos`, `stg_itens` | Staging views: source rows already shaped like the dimensions, with the attribute hash |
| `sp_carregar_dw()` | Orchestrates a load: extends the calendar, then loads dimensions and facts in one transaction that commits only if the quality gate passes |
| `sp_carregar_dimensoes(agora, OUT versoes)` | SCD 1 upserts and SCD 2 close-and-insert |
| `sp_carregar_fatos(agora, OUT itens, OUT ordens, OUT meses)` | Incremental line-item fact, order snapshot upsert and inventory snapshot rebuild |
| `sp_gerar_calendario(de, ate)` | Adds the missing days in a range to `dim_data` |
| `fn_diferenca_receita()` | Source revenue minus data mart revenue (0 when reconciled) |
