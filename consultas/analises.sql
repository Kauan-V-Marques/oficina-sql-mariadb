-- =============================================================
-- Análises para BI: funções de janela avançadas sobre a camada
-- analítica (vw_fato_itens_os, vw_clientes_rfm, vw_estoque_mensal)
-- =============================================================

USE oficina;

-- 1) Faturamento mensal com média móvel de 3 meses e participação no ano
SELECT mes,
       faturamento,
       ROUND(AVG(faturamento) OVER (ORDER BY mes ROWS BETWEEN 2 PRECEDING AND CURRENT ROW), 2) AS media_movel_3m,
       ROUND(100 * faturamento / SUM(faturamento) OVER (PARTITION BY LEFT(mes, 4)), 1)        AS pct_do_ano
  FROM vw_faturamento_mensal
 ORDER BY mes;

-- 2) Mix de receita por mês: mão de obra x peças (pivot com agregação condicional)
SELECT mes,
       SUM(IF(tipo_item = 'servico', valor, 0))                                AS mao_de_obra,
       SUM(IF(tipo_item = 'peca',    valor, 0))                                AS pecas,
       ROUND(100 * SUM(IF(tipo_item = 'peca', valor, 0)) / SUM(valor), 1)      AS pct_pecas
  FROM vw_fato_itens_os
 GROUP BY mes
 ORDER BY mes;

-- 3) Curva ABC das peças por receita (Pareto: A = 80%, B = até 95%, C = resto)
WITH receita AS (
    SELECT item, SUM(valor) AS receita
      FROM vw_fato_itens_os
     WHERE tipo_item = 'peca'
     GROUP BY item_id, item
),
acumulado AS (
    SELECT item,
           receita,
           ROUND(100 * SUM(receita) OVER (ORDER BY receita DESC, item
                                          ROWS UNBOUNDED PRECEDING) / SUM(receita) OVER (), 1) AS pct_acumulado
      FROM receita
)
SELECT item,
       receita,
       pct_acumulado,
       CASE WHEN pct_acumulado - 100 * receita / SUM(receita) OVER () < 80 THEN 'A'
            WHEN pct_acumulado - 100 * receita / SUM(receita) OVER () < 95 THEN 'B'
            ELSE 'C' END AS classe
  FROM acumulado
 ORDER BY receita DESC;

-- 4) Serviço mais vendido de cada mecânico (top-N por grupo com ROW_NUMBER)
WITH vendas AS (
    SELECT f.mecanico_id,
           f.item,
           SUM(f.quantidade) AS vezes,
           SUM(f.valor)      AS receita,
           ROW_NUMBER() OVER (PARTITION BY f.mecanico_id
                              ORDER BY SUM(f.quantidade) DESC, SUM(f.valor) DESC) AS ordem
      FROM vw_fato_itens_os f
     WHERE f.tipo_item = 'servico'
     GROUP BY f.mecanico_id, f.item_id, f.item
)
SELECT m.nome AS mecanico, v.item AS servico_principal, v.vezes, v.receita
  FROM vendas v
  JOIN mecanicos m ON m.id = v.mecanico_id
 WHERE v.ordem = 1
 ORDER BY v.receita DESC;

-- 5) Tempo de atendimento (horas entre abertura e conclusão): mediana e P90 por mecânico
SELECT DISTINCT
       m.nome AS mecanico,
       COUNT(*) OVER (PARTITION BY m.id) AS ordens,
       ROUND(PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY TIMESTAMPDIFF(MINUTE, os.aberta_em, os.concluida_em) / 60)
             OVER (PARTITION BY m.id), 1) AS mediana_horas,
       ROUND(PERCENTILE_CONT(0.9) WITHIN GROUP (ORDER BY TIMESTAMPDIFF(MINUTE, os.aberta_em, os.concluida_em) / 60)
             OVER (PARTITION BY m.id), 1) AS p90_horas
  FROM ordens_servico os
  JOIN mecanicos m ON m.id = os.mecanico_id
 WHERE os.status = 'concluida'
 ORDER BY mediana_horas;

-- 6) Intervalo entre visitas de cada veículo (LAG) e média de km rodados por dia
WITH visitas AS (
    SELECT os.veiculo_id,
           os.aberta_em,
           DATEDIFF(os.aberta_em, LAG(os.aberta_em) OVER w)  AS dias_desde_anterior,
           os.km_entrada - LAG(os.km_entrada) OVER w         AS km_desde_anterior
      FROM ordens_servico os
     WHERE os.status = 'concluida'
    WINDOW w AS (PARTITION BY os.veiculo_id ORDER BY os.aberta_em)
)
SELECT v.placa,
       COUNT(dias_desde_anterior)                                  AS retornos,
       ROUND(AVG(dias_desde_anterior))                             AS dias_medios_entre_visitas,
       ROUND(SUM(km_desde_anterior) / SUM(dias_desde_anterior), 1) AS km_por_dia
  FROM visitas
  JOIN veiculos v ON v.id = visitas.veiculo_id
 GROUP BY v.id, v.placa
HAVING retornos > 0
 ORDER BY dias_medios_entre_visitas;

-- 7) Resumo dos segmentos RFM para a equipe de relacionamento
SELECT segmento,
       COUNT(*)                     AS clientes,
       SUM(valor)                   AS valor_total,
       ROUND(AVG(recencia_dias))    AS recencia_media_dias,
       GROUP_CONCAT(nome ORDER BY valor DESC SEPARATOR ', ') AS clientes_do_segmento
  FROM vw_clientes_rfm
 GROUP BY segmento
 ORDER BY valor_total DESC;

-- 8) Peças cujo saldo caiu abaixo do mínimo em algum fim de mês (ruptura histórica)
SELECT e.codigo, e.descricao, e.mes, e.saldo_fim_mes, p.estoque_minimo
  FROM vw_estoque_mensal e
  JOIN pecas p ON p.codigo = e.codigo
 WHERE e.saldo_fim_mes < p.estoque_minimo
 ORDER BY e.codigo, e.mes;
