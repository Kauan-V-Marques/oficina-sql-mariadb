-- =============================================================
-- Fechamento mensal
--   * sp_fechar_mes grava um retrato do mês (receita, OS, estoque)
--     e trava o período: nada mais pode ser lançado com data dentro
--     de um mês fechado
--   * os meses são fechados em ordem e só depois de terminarem
--   * sp_reabrir_mes desfaz o último fechamento, com motivo auditado
-- =============================================================

USE oficina;

CREATE TABLE fechamentos_mensais (
    mes               CHAR(7)        PRIMARY KEY,           -- AAAA-MM
    ordens_concluidas INT UNSIGNED   NOT NULL,
    ordens_canceladas INT UNSIGNED   NOT NULL,
    receita_servicos  DECIMAL(12, 2) NOT NULL,
    receita_pecas     DECIMAL(12, 2) NOT NULL,
    receita_total     DECIMAL(12, 2) AS (receita_servicos + receita_pecas) STORED,
    ticket_medio      DECIMAL(10, 2) NULL,
    unidades_estoque  INT            NOT NULL,
    valor_estoque     DECIMAL(12, 2) NOT NULL,
    fechado_em        DATETIME(6)    NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
    fechado_por       VARCHAR(160)   NOT NULL,
    CONSTRAINT ck_fechamento_mes CHECK (mes REGEXP '^[0-9]{4}-(0[1-9]|1[0-2])$')
) ENGINE = InnoDB;

DELIMITER //

-- Último mês fechado ('AAAA-MM') ou NULL se nenhum foi fechado
CREATE FUNCTION fn_ultimo_mes_fechado()
RETURNS CHAR(7)
NOT DETERMINISTIC
READS SQL DATA
BEGIN
    RETURN (SELECT MAX(mes) FROM fechamentos_mensais);
END //

-- Indica se uma data cai em um período já fechado
CREATE FUNCTION fn_periodo_fechado(p_data DATETIME)
RETURNS BOOLEAN
NOT DETERMINISTIC
READS SQL DATA
BEGIN
    RETURN p_data IS NOT NULL
       AND DATE_FORMAT(p_data, '%Y-%m') <= COALESCE((SELECT MAX(mes) FROM fechamentos_mensais), '0000-00');
END //

CREATE PROCEDURE sp_fechar_mes(IN p_mes CHAR(7))
BEGIN
    DECLARE v_inicio DATE;
    DECLARE v_fim_exclusivo DATE;
    DECLARE v_ultimo CHAR(7);

    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        ROLLBACK;
        RESIGNAL;
    END;

    IF p_mes IS NULL OR p_mes NOT REGEXP '^[0-9]{4}-(0[1-9]|1[0-2])$' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Mes invalido; use o formato AAAA-MM';
    END IF;

    SET v_inicio = CONCAT(p_mes, '-01');
    SET v_fim_exclusivo = v_inicio + INTERVAL 1 MONTH;

    IF v_fim_exclusivo > CURRENT_DATE THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Mes ainda nao terminou';
    END IF;

    START TRANSACTION;

    -- Trava a tabela de fechamentos: dois fechamentos simultâneos são serializados
    SELECT MAX(mes) INTO v_ultimo FROM fechamentos_mensais FOR UPDATE;

    IF v_ultimo IS NOT NULL AND p_mes <= v_ultimo THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Mes ja esta fechado';
    END IF;
    IF v_ultimo IS NOT NULL
       AND p_mes <> DATE_FORMAT(CONCAT(v_ultimo, '-01') + INTERVAL 1 MONTH, '%Y-%m') THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Feche os meses em ordem: ha um mes anterior em aberto';
    END IF;

    -- OS aberta até o fim do mês e ainda não encerrada impede o fechamento
    IF EXISTS (SELECT 1 FROM ordens_servico
                WHERE status IN ('aberta', 'em_andamento') AND aberta_em < v_fim_exclusivo) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Ha ordens de servico do periodo ainda em aberto';
    END IF;

    INSERT INTO fechamentos_mensais (mes, ordens_concluidas, ordens_canceladas, receita_servicos,
                                     receita_pecas, ticket_medio, unidades_estoque, valor_estoque, fechado_por)
    SELECT p_mes,
           (SELECT COUNT(*) FROM ordens_servico
             WHERE status = 'concluida' AND concluida_em >= v_inicio AND concluida_em < v_fim_exclusivo),
           (SELECT COUNT(*) FROM ordens_servico
             WHERE status = 'cancelada' AND aberta_em >= v_inicio AND aberta_em < v_fim_exclusivo),
           (SELECT COALESCE(SUM(valor_servicos), 0) FROM ordens_servico
             WHERE status = 'concluida' AND concluida_em >= v_inicio AND concluida_em < v_fim_exclusivo),
           (SELECT COALESCE(SUM(valor_pecas), 0) FROM ordens_servico
             WHERE status = 'concluida' AND concluida_em >= v_inicio AND concluida_em < v_fim_exclusivo),
           (SELECT ROUND(AVG(valor_total), 2) FROM ordens_servico
             WHERE status = 'concluida' AND concluida_em >= v_inicio AND concluida_em < v_fim_exclusivo),
           -- Saldo no fim do mês = saldo atual - o que se movimentou depois
           e.unidades,
           e.valor,
           USER()
      FROM (SELECT SUM(p.estoque - COALESCE(m.depois, 0))           AS unidades,
                   SUM((p.estoque - COALESCE(m.depois, 0)) * p.preco) AS valor
              FROM pecas p
              LEFT JOIN (SELECT peca_id, SUM(IF(tipo = 'entrada', quantidade, -quantidade)) AS depois
                           FROM movimentacoes_estoque
                          WHERE criado_em >= v_fim_exclusivo
                          GROUP BY peca_id) m ON m.peca_id = p.id) e;

    COMMIT;
END //

CREATE PROCEDURE sp_reabrir_mes(IN p_mes CHAR(7), IN p_motivo VARCHAR(300))
BEGIN
    DECLARE v_antes JSON;
    DECLARE v_existe INT;

    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        ROLLBACK;
        RESIGNAL;
    END;

    IF p_motivo IS NULL OR CHAR_LENGTH(TRIM(p_motivo)) < 10 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Informe o motivo da reabertura (minimo 10 caracteres)';
    END IF;

    START TRANSACTION;

    SELECT COUNT(*) INTO v_existe FROM fechamentos_mensais WHERE mes = p_mes FOR UPDATE;
    IF v_existe = 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Mes nao esta fechado';
    END IF;
    IF p_mes <> (SELECT MAX(mes) FROM fechamentos_mensais) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'So o ultimo mes fechado pode ser reaberto';
    END IF;

    SELECT JSON_OBJECT('mes', mes, 'receita_total', receita_total, 'ordens_concluidas', ordens_concluidas,
                       'fechado_por', fechado_por, 'motivo_reabertura', p_motivo)
      INTO v_antes
      FROM fechamentos_mensais WHERE mes = p_mes;

    DELETE FROM fechamentos_mensais WHERE mes = p_mes;

    INSERT INTO auditoria (tabela, registro_id, operacao, antes, usuario)
    VALUES ('fechamentos_mensais', REPLACE(p_mes, '-', '') + 0, 'DELETE', v_antes, USER());
    COMMIT;
END //

-- ---------- Trava de período ----------

CREATE TRIGGER trg_os_bi_periodo BEFORE INSERT ON ordens_servico
FOR EACH ROW
BEGIN
    IF fn_periodo_fechado(NEW.aberta_em) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Periodo ja fechado: OS nao pode ser aberta nessa data';
    END IF;
END //

-- Roda depois de trg_os_bu, que preenche a data de conclusão
CREATE TRIGGER trg_os_bu_periodo BEFORE UPDATE ON ordens_servico
FOR EACH ROW FOLLOWS trg_os_bu
BEGIN
    IF NEW.status = 'concluida' AND OLD.status <> 'concluida' AND fn_periodo_fechado(NEW.concluida_em) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Periodo ja fechado: OS nao pode ser concluida nessa data';
    END IF;
END //

CREATE TRIGGER trg_mov_bi_periodo BEFORE INSERT ON movimentacoes_estoque
FOR EACH ROW
BEGIN
    IF fn_periodo_fechado(NEW.criado_em) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Periodo ja fechado: movimentacao nao pode ter essa data';
    END IF;
END //

CREATE TRIGGER trg_mov_bu_periodo BEFORE UPDATE ON movimentacoes_estoque
FOR EACH ROW
BEGIN
    IF fn_periodo_fechado(OLD.criado_em) OR fn_periodo_fechado(NEW.criado_em) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Periodo ja fechado: movimentacao nao pode ser alterada';
    END IF;
END //

DELIMITER ;

-- Fechamentos com variação sobre o mês anterior e conferência contra os
-- dados vivos (diferenca = 0 prova que o período travado não mudou)
CREATE OR REPLACE VIEW vw_fechamentos AS
SELECT f.mes,
       f.ordens_concluidas,
       f.receita_total,
       f.ticket_medio,
       ROUND(100 * (f.receita_total / LAG(f.receita_total) OVER (ORDER BY f.mes) - 1), 1) AS variacao_receita_pct,
       SUM(f.receita_total) OVER (PARTITION BY LEFT(f.mes, 4) ORDER BY f.mes)            AS receita_acumulada_ano,
       f.valor_estoque,
       f.receita_total - COALESCE(fm.faturamento, 0)                                     AS diferenca_dados_vivos,
       f.fechado_por,
       f.fechado_em
  FROM fechamentos_mensais f
  LEFT JOIN vw_faturamento_mensal fm ON fm.mes = f.mes;

-- Fecha o histórico de exemplo: janeiro a setembro de 2026 (outubro ainda
-- tem OS em aberto)
CALL sp_fechar_mes('2026-01');
CALL sp_fechar_mes('2026-02');
CALL sp_fechar_mes('2026-03');
CALL sp_fechar_mes('2026-04');
CALL sp_fechar_mes('2026-05');
CALL sp_fechar_mes('2026-06');
CALL sp_fechar_mes('2026-07');
CALL sp_fechar_mes('2026-08');
CALL sp_fechar_mes('2026-09');
