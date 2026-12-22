-- =============================================================
-- Visões prontas para o balcão e para a gestão
-- =============================================================

USE oficina;

-- OS com cliente, veículo e mecânico em uma linha só
CREATE OR REPLACE VIEW vw_ordens_detalhadas AS
SELECT os.id                                   AS os_id,
       os.status,
       os.aberta_em,
       os.concluida_em,
       c.nome                                  AS cliente,
       v.placa,
       CONCAT(v.marca, ' ', v.modelo, ' ', v.ano) AS veiculo,
       m.nome                                  AS mecanico,
       os.km_entrada,
       os.valor_servicos,
       os.valor_pecas,
       os.valor_total
  FROM ordens_servico os
  JOIN veiculos  v ON v.id = os.veiculo_id
  JOIN clientes  c ON c.id = v.cliente_id
  JOIN mecanicos m ON m.id = os.mecanico_id;

-- Peças no estoque mínimo ou abaixo, com sugestão de compra
CREATE OR REPLACE VIEW vw_pecas_para_repor AS
SELECT p.codigo,
       p.descricao,
       p.estoque,
       p.estoque_minimo,
       -- Repõe até o dobro do mínimo; peça sem mínimo definido e zerada pede ao menos 1
       GREATEST((p.estoque_minimo * 2) - p.estoque, 1) AS sugestao_compra
  FROM pecas p
 WHERE p.estoque <= p.estoque_minimo;

-- Faturamento por mês (somente OS concluídas)
CREATE OR REPLACE VIEW vw_faturamento_mensal AS
SELECT DATE_FORMAT(os.concluida_em, '%Y-%m') AS mes,
       COUNT(*)                              AS ordens_concluidas,
       SUM(os.valor_servicos)                AS servicos,
       SUM(os.valor_pecas)                   AS pecas,
       SUM(os.valor_total)                   AS faturamento,
       ROUND(AVG(os.valor_total), 2)         AS ticket_medio
  FROM ordens_servico os
 WHERE os.status = 'concluida'
 GROUP BY DATE_FORMAT(os.concluida_em, '%Y-%m');

-- Produtividade de cada mecânico
CREATE OR REPLACE VIEW vw_desempenho_mecanicos AS
SELECT m.id                                                         AS mecanico_id,
       m.nome,
       m.especialidade,
       COUNT(os.id)                                                 AS ordens_concluidas,
       COALESCE(SUM(os.valor_total), 0)                             AS faturamento,
       ROUND(AVG(TIMESTAMPDIFF(MINUTE, os.aberta_em, os.concluida_em)) / 60, 1) AS horas_medias_por_os
  FROM mecanicos m
  LEFT JOIN ordens_servico os ON os.mecanico_id = m.id AND os.status = 'concluida'
 GROUP BY m.id, m.nome, m.especialidade;

-- Histórico de cada veículo
CREATE OR REPLACE VIEW vw_historico_veiculos AS
SELECT v.placa,
       CONCAT(v.marca, ' ', v.modelo)  AS veiculo,
       c.nome                          AS cliente,
       COUNT(os.id)                    AS visitas,
       MAX(os.km_entrada)              AS ultima_km,
       MAX(os.aberta_em)               AS ultima_visita,
       COALESCE(SUM(os.valor_total), 0) AS total_gasto
  FROM veiculos v
  JOIN clientes c ON c.id = v.cliente_id
  LEFT JOIN ordens_servico os ON os.veiculo_id = v.id AND os.status = 'concluida'
 GROUP BY v.id, v.placa, v.marca, v.modelo, c.nome;

-- Fila do balcão: OS ainda não concluídas, das mais antigas para as mais novas
CREATE OR REPLACE VIEW vw_ordens_em_aberto AS
SELECT os.id                                     AS os_id,
       os.status,
       v.placa,
       c.nome                                    AS cliente,
       m.nome                                    AS mecanico,
       os.aberta_em,
       DATEDIFF(CURRENT_DATE, DATE(os.aberta_em)) AS dias_em_aberto,
       os.valor_total                            AS valor_parcial
  FROM ordens_servico os
  JOIN veiculos  v ON v.id = os.veiculo_id
  JOIN clientes  c ON c.id = v.cliente_id
  JOIN mecanicos m ON m.id = os.mecanico_id
 WHERE os.status IN ('aberta', 'em_andamento')
 ORDER BY os.aberta_em;

-- =============================================================
-- Camada analítica (para Power BI / ferramentas de BI)
-- =============================================================

-- Fato no grão "item da OS": uma linha por serviço ou peça lançado em OS
-- concluída, já com as chaves e atributos das dimensões. É a tabela que
-- se importa no modelo estrela de um dashboard.
CREATE OR REPLACE VIEW vw_fato_itens_os AS
SELECT os.id                          AS os_id,
       DATE(os.concluida_em)          AS data_conclusao,
       DATE_FORMAT(os.concluida_em, '%Y-%m') AS mes,
       v.cliente_id,
       os.veiculo_id,
       os.mecanico_id,
       'servico'                      AS tipo_item,
       s.id                           AS item_id,
       s.descricao                    AS item,
       oss.quantidade,
       oss.preco_unitario,
       oss.quantidade * oss.preco_unitario AS valor
  FROM ordens_servico os
  JOIN veiculos v     ON v.id = os.veiculo_id
  JOIN os_servicos oss ON oss.os_id = os.id
  JOIN servicos s     ON s.id = oss.servico_id
 WHERE os.status = 'concluida'
UNION ALL
SELECT os.id,
       DATE(os.concluida_em),
       DATE_FORMAT(os.concluida_em, '%Y-%m'),
       v.cliente_id,
       os.veiculo_id,
       os.mecanico_id,
       'peca',
       p.id,
       p.descricao,
       osp.quantidade,
       osp.preco_unitario,
       osp.quantidade * osp.preco_unitario
  FROM ordens_servico os
  JOIN veiculos v  ON v.id = os.veiculo_id
  JOIN os_pecas osp ON osp.os_id = os.id
  JOIN pecas p     ON p.id = osp.peca_id
 WHERE os.status = 'concluida';

-- Saldo de estoque no fim de cada mês, reconstruído de trás para frente:
-- saldo atual - tudo o que se movimentou depois daquele mês
CREATE OR REPLACE VIEW vw_estoque_mensal AS
WITH mov AS (
    SELECT peca_id,
           DATE_FORMAT(criado_em, '%Y-%m')                   AS mes,
           SUM(IF(tipo = 'entrada', quantidade, 0))          AS entradas,
           SUM(IF(tipo = 'saida',   quantidade, 0))          AS saidas
      FROM movimentacoes_estoque
     GROUP BY peca_id, DATE_FORMAT(criado_em, '%Y-%m')
)
SELECT p.codigo,
       p.descricao,
       mov.mes,
       mov.entradas,
       mov.saidas,
       p.estoque
         - SUM(mov.entradas - mov.saidas) OVER (PARTITION BY mov.peca_id)
         + SUM(mov.entradas - mov.saidas) OVER (PARTITION BY mov.peca_id ORDER BY mov.mes) AS saldo_fim_mes
  FROM mov
  JOIN pecas p ON p.id = mov.peca_id;

-- Segmentação RFM de clientes (recência, frequência e valor), com notas
-- de 1 a 3 por NTILE; usada para campanhas de relacionamento
CREATE OR REPLACE VIEW vw_clientes_rfm AS
WITH base AS (
    SELECT c.id                                       AS cliente_id,
           c.nome,
           DATEDIFF(CURRENT_DATE, MAX(os.concluida_em)) AS recencia_dias,
           COUNT(*)                                   AS frequencia,
           SUM(os.valor_total)                        AS valor
      FROM clientes c
      JOIN veiculos v        ON v.cliente_id = c.id
      JOIN ordens_servico os ON os.veiculo_id = v.id AND os.status = 'concluida'
     GROUP BY c.id, c.nome
),
notas AS (
    SELECT base.*,
           NTILE(3) OVER (ORDER BY recencia_dias DESC) AS r,
           NTILE(3) OVER (ORDER BY frequencia, valor)  AS f,
           NTILE(3) OVER (ORDER BY valor)              AS m
      FROM base
)
SELECT cliente_id,
       nome,
       recencia_dias,
       frequencia,
       valor,
       CONCAT(r, f, m) AS rfm,
       CASE
           WHEN r = 3 AND f >= 2 AND m >= 2 THEN 'fiel'
           WHEN r = 1 AND m >= 2            THEN 'em risco'
           WHEN r = 1                       THEN 'inativo'
           ELSE 'regular'
       END             AS segmento
  FROM notas;
