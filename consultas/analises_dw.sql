-- =============================================================
-- Análises sobre o modelo estrela (oficina_dw): o tipo de consulta
-- que um dashboard faz, só com joins de fato para dimensão
-- =============================================================

USE oficina_dw;

-- 1) Receita por dia útil em cada mês: normaliza meses com mais ou menos
--    feriados e fins de semana (dim_data.dia_util)
WITH dias AS (
    SELECT ano_mes, SUM(dia_util) AS dias_uteis
      FROM dim_data
     GROUP BY ano_mes
)
SELECT d.ano_mes,
       dias.dias_uteis,
       SUM(f.valor)                              AS receita,
       ROUND(SUM(f.valor) / dias.dias_uteis, 2)  AS receita_por_dia_util
  FROM fato_itens_os f
  JOIN dim_data d ON d.data_key = f.data_key
  JOIN dias       ON dias.ano_mes = d.ano_mes
 GROUP BY d.ano_mes, dias.dias_uteis
 ORDER BY d.ano_mes;

-- 2) Mix de receita por categoria de item e trimestre (pivot)
SELECT i.categoria,
       SUM(IF(d.trimestre = 1, f.valor, 0)) AS t1,
       SUM(IF(d.trimestre = 2, f.valor, 0)) AS t2,
       SUM(IF(d.trimestre = 3, f.valor, 0)) AS t3,
       SUM(IF(d.trimestre = 4, f.valor, 0)) AS t4,
       SUM(f.valor)                         AS total,
       ROUND(100 * SUM(f.valor) / SUM(SUM(f.valor)) OVER (), 1) AS pct
  FROM fato_itens_os f
  JOIN dim_item i ON i.item_key = f.item_key
  JOIN dim_data d ON d.data_key = f.data_key
 GROUP BY i.categoria
 ORDER BY total DESC;

-- 3) Receita por dia da semana em que a OS foi concluída
SELECT d.dia_semana,
       d.nome_dia,
       COUNT(DISTINCT f.os_id) AS ordens,
       SUM(f.valor)            AS receita
  FROM fato_itens_os f
  JOIN dim_data d ON d.data_key = f.data_key
 GROUP BY d.dia_semana, d.nome_dia
 ORDER BY d.dia_semana;

-- 4) Receita por faixa de idade do veículo na data do serviço
SELECT CASE
           WHEN d.ano - v.ano_modelo <= 3 THEN '0-3 anos'
           WHEN d.ano - v.ano_modelo <= 7 THEN '4-7 anos'
           ELSE '8+ anos'
       END                                  AS idade_veiculo,
       COUNT(DISTINCT f.os_id)               AS ordens,
       SUM(f.valor)                          AS receita,
       ROUND(SUM(f.valor) / COUNT(DISTINCT f.os_id), 2) AS ticket_medio
  FROM fato_itens_os f
  JOIN dim_veiculo v ON v.veiculo_key = f.veiculo_key
  JOIN dim_data d    ON d.data_key = f.data_key
 GROUP BY idade_veiculo
 ORDER BY idade_veiculo;

-- 5) Valor do estoque no fim de cada mês e variação (snapshot periódico)
SELECT d.ano_mes,
       SUM(e.saldo_fim)                                       AS unidades,
       SUM(e.valor_estoque)                                   AS valor_estoque,
       SUM(e.valor_estoque) - LAG(SUM(e.valor_estoque)) OVER (ORDER BY d.ano_mes) AS variacao,
       SUM(e.abaixo_minimo)                                   AS pecas_abaixo_do_minimo
  FROM fato_estoque_mensal e
  JOIN dim_data d ON d.data_key = e.mes_key
 GROUP BY d.ano_mes
 ORDER BY d.ano_mes;

-- 6) Situação da carteira de OS (snapshot acumulado)
SELECT f.status,
       COUNT(*)                          AS ordens,
       SUM(f.valor_total)                AS valor,
       ROUND(AVG(f.horas_ate_conclusao), 1) AS horas_medias,
       MIN(d.data)                       AS mais_antiga
  FROM fato_ordens f
  JOIN dim_data d ON d.data_key = f.data_abertura_key
 GROUP BY f.status
 ORDER BY FIELD(f.status, 'aberta', 'em_andamento', 'concluida', 'cancelada');

-- 7) Histórico de preço de lista (SCD tipo 2) com variação entre versões
SELECT i.codigo,
       i.descricao,
       i.preco_lista,
       i.valido_de,
       NULLIF(i.valido_ate, '9999-12-31') AS valido_ate,
       ROUND(100 * (i.preco_lista / LAG(i.preco_lista) OVER w - 1), 1) AS reajuste_pct
  FROM dim_item i
WINDOW w AS (PARTITION BY i.tipo_item, i.item_id ORDER BY i.valido_de)
 ORDER BY i.codigo, i.valido_de;

-- 8) Últimas execuções da carga
SELECT id, status, novas_versoes_dim, itens_inseridos, ordens_no_snapshot, meses_estoque,
       TIMESTAMPDIFF(MICROSECOND, iniciada_em, finalizada_em) / 1000 AS duracao_ms
  FROM etl_execucoes
 ORDER BY id DESC
 LIMIT 5;
