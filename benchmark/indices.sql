-- =============================================================
-- Benchmark dos índices de ordens_servico
--
-- Copia a estrutura da tabela (com os mesmos índices) para o banco
-- oficina_bench, gera 200 mil OS sintéticas e mede, para cada
-- consulta típica, quantas linhas o MariaDB lê com e sem o índice
-- que a atende. A medida vem dos contadores Handler_read_* da sessão:
-- é determinística (não depende da máquina, como o tempo) e mostra o
-- trabalho que o índice evita.
--
-- O script falha (SIGNAL) se algum índice deixar de reduzir as
-- leituras em pelo menos 4 vezes, então uma regressão quebra o CI.
-- =============================================================

DROP DATABASE IF EXISTS oficina_bench;
CREATE DATABASE oficina_bench;
USE oficina_bench;

-- Mesma estrutura e índices; sem triggers e sem chaves estrangeiras
CREATE TABLE ordens LIKE oficina.ordens_servico;

-- 200 mil OS em 2025-2026: 8 mecânicos, 5 mil veículos, ~4% em aberto.
-- Os "aleatórios" são aritmética modular, então toda execução gera os
-- mesmos dados. seq_1_to_200000 vem do engine Sequence do MariaDB.
INSERT INTO ordens (veiculo_id, mecanico_id, status, km_entrada, aberta_em, concluida_em,
                    valor_servicos, valor_pecas)
SELECT veiculo_id, mecanico_id, status, km, aberta_em,
       IF(status = 'concluida', aberta_em + INTERVAL (60 + seq * 37 % 2880) MINUTE, NULL),
       servicos, pecas
  FROM (SELECT seq,
               1 + seq * 7919 % 5000                                   AS veiculo_id,
               1 + seq % 8                                             AS mecanico_id,
               CASE WHEN seq % 50 = 0 THEN 'aberta'
                    WHEN seq % 50 = 1 THEN 'em_andamento'
                    WHEN seq % 50 = 2 THEN 'cancelada'
                    ELSE 'concluida' END                               AS status,
               10000 + seq % 150000                                    AS km,
               TIMESTAMP '2025-01-01 07:00:00' + INTERVAL (seq * 104729 % (729 * 1440)) MINUTE AS aberta_em,
               50 + seq * 31 % 900                                     AS servicos,
               seq * 17 % 1500                                         AS pecas
          FROM seq_1_to_200000) g;

ANALYZE TABLE ordens PERSISTENT FOR ALL;

CREATE TABLE resultados (
    consulta       VARCHAR(60) PRIMARY KEY,
    indice         VARCHAR(64) NOT NULL,
    linhas_sem     BIGINT      NOT NULL,
    linhas_com     BIGINT      NOT NULL,
    ms_sem         DECIMAL(10, 1) NOT NULL,
    ms_com         DECIMAL(10, 1) NOT NULL
);

DELIMITER //

-- Total de leituras de linhas feitas pela sessão até agora
CREATE FUNCTION leituras()
RETURNS BIGINT
NOT DETERMINISTIC
READS SQL DATA
BEGIN
    RETURN (SELECT SUM(VARIABLE_VALUE)
              FROM information_schema.SESSION_STATUS
             WHERE VARIABLE_NAME IN ('HANDLER_READ_FIRST', 'HANDLER_READ_KEY', 'HANDLER_READ_LAST',
                                     'HANDLER_READ_NEXT', 'HANDLER_READ_PREV', 'HANDLER_READ_RND',
                                     'HANDLER_READ_RND_NEXT'));
END //

-- Roda a mesma consulta ignorando e forçando o índice e guarda as leituras
CREATE PROCEDURE medir(IN p_consulta VARCHAR(60), IN p_indice VARCHAR(64),
                       IN p_select TEXT, IN p_where TEXT)
BEGIN
    DECLARE v_custo_medida, v_antes, v_sem, v_com BIGINT;
    DECLARE v_t0, v_t1 DATETIME(6);

    -- Ler os contadores também conta leituras: desconta esse custo fixo
    SET v_antes = leituras();
    SET v_custo_medida = leituras() - v_antes;

    SET v_t0 = NOW(6);
    SET v_antes = leituras();
    EXECUTE IMMEDIATE CONCAT(p_select, ' INTO @r1, @r2 FROM ordens IGNORE INDEX (', p_indice, ') WHERE ', p_where);
    SET v_sem = leituras() - v_antes - v_custo_medida;
    SET v_t1 = NOW(6);

    SET v_antes = leituras();
    EXECUTE IMMEDIATE CONCAT(p_select, ' INTO @r3, @r4 FROM ordens FORCE INDEX (', p_indice, ') WHERE ', p_where);
    SET v_com = leituras() - v_antes - v_custo_medida;

    -- Mesmo resultado com e sem o índice: o índice só muda o caminho
    IF NOT (@r1 <=> @r3 AND @r2 <=> @r4) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Consulta com e sem indice devolveu resultados diferentes';
    END IF;

    INSERT INTO resultados
    VALUES (p_consulta, p_indice, v_sem, v_com,
            TIMESTAMPDIFF(MICROSECOND, v_t0, v_t1) / 1000,
            TIMESTAMPDIFF(MICROSECOND, v_t1, NOW(6)) / 1000);
END //

DELIMITER ;

CALL medir('historico de um veiculo', 'idx_os_veiculo_status',
           'SELECT COUNT(*), SUM(valor_total)',
           'veiculo_id = 42');
CALL medir('fila do balcao (OS em aberto)', 'idx_os_status',
           'SELECT COUNT(*), MIN(aberta_em)',
           'status IN (''aberta'', ''em_andamento'')');
CALL medir('faturamento de um mes', 'idx_os_concluida_em',
           'SELECT COUNT(*), SUM(valor_total)',
           'concluida_em >= ''2026-03-01'' AND concluida_em < ''2026-04-01''');
CALL medir('receita de um mecanico no trimestre', 'idx_os_mecanico_status_conclusao',
           'SELECT COUNT(*), SUM(valor_total)',
           'mecanico_id = 3 AND status = ''concluida'' AND concluida_em >= ''2026-04-01'' AND concluida_em < ''2026-07-01''');

SELECT consulta,
       indice,
       linhas_sem                     AS linhas_lidas_sem_indice,
       linhas_com                     AS linhas_lidas_com_indice,
       ROUND(linhas_sem / linhas_com) AS reducao_x,
       ms_sem,
       ms_com
  FROM resultados
 ORDER BY reducao_x DESC;

-- Plano escolhido pelo otimizador sem nenhuma dica
EXPLAIN SELECT SUM(valor_total) FROM ordens
         WHERE mecanico_id = 3 AND status = 'concluida'
           AND concluida_em >= '2026-04-01' AND concluida_em < '2026-07-01';

-- Portão: cada índice precisa cortar as leituras em pelo menos 4 vezes
DELIMITER //
CREATE PROCEDURE verificar()
BEGIN
    DECLARE v_msg VARCHAR(300);
    SELECT CONCAT('Indice ineficiente: ', GROUP_CONCAT(indice)) INTO v_msg
      FROM resultados
     WHERE linhas_com * 4 > linhas_sem
    HAVING COUNT(*) > 0;
    IF v_msg IS NOT NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_msg;
    END IF;
    SELECT CONCAT('Benchmark ok: ', COUNT(*), ' indices reduzem as leituras em 4x ou mais') AS resultado
      FROM resultados;
END //
DELIMITER ;
CALL verificar();

DROP DATABASE oficina_bench;
