-- =============================================================
-- Data mart (modelo estrela) para BI: banco oficina_dw
--
--   dim_data        calendário com feriados nacionais e dias úteis
--   dim_cliente     SCD tipo 1 (sobrescreve), CPF mascarado (LGPD)
--   dim_veiculo     SCD tipo 1
--   dim_mecanico    SCD tipo 2 (histórico de especialidade e status)
--   dim_item        SCD tipo 2 (histórico de preço de serviços e peças)
--   fato_itens_os   transacional, grão item de OS concluída
--   fato_ordens     snapshot acumulado, grão OS (todas as situações)
--   fato_estoque_mensal  snapshot periódico, grão peça x fim de mês
--
-- A carga é incremental, idempotente, transacional, registrada em
-- etl_execucoes e só é confirmada se reconciliar com a origem.
-- =============================================================

DROP DATABASE IF EXISTS oficina_dw;
CREATE DATABASE oficina_dw CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
USE oficina_dw;

-- ---------- Dimensões ----------

CREATE TABLE dim_data (
    data_key      INT UNSIGNED     PRIMARY KEY,          -- AAAAMMDD
    data          DATE             NOT NULL,
    ano           SMALLINT         NOT NULL,
    trimestre     TINYINT          NOT NULL,
    mes           TINYINT          NOT NULL,
    nome_mes      VARCHAR(10)      NOT NULL,
    ano_mes       CHAR(7)          NOT NULL,
    dia           TINYINT          NOT NULL,
    dia_semana    TINYINT          NOT NULL,              -- ISO: 1 = segunda
    nome_dia      VARCHAR(10)      NOT NULL,
    fim_de_semana BOOLEAN          NOT NULL,
    feriado       VARCHAR(40)      NULL,
    dia_util      BOOLEAN          NOT NULL,
    fim_do_mes    BOOLEAN          NOT NULL,
    CONSTRAINT uq_dim_data_data UNIQUE (data),
    INDEX idx_dim_data_ano_mes (ano_mes)
) ENGINE = InnoDB;

CREATE TABLE dim_cliente (
    cliente_key   INT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
    cliente_id    INT UNSIGNED NOT NULL,
    nome          VARCHAR(120) NOT NULL,
    cpf_mascarado CHAR(14)     NOT NULL,                  -- ***.***.***-NN
    dominio_email VARCHAR(80)  NULL,
    cliente_desde DATE         NOT NULL,
    atualizado_em DATETIME(6)  NOT NULL,
    CONSTRAINT uq_dim_cliente_id UNIQUE (cliente_id)
) ENGINE = InnoDB;

CREATE TABLE dim_veiculo (
    veiculo_key   INT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
    veiculo_id    INT UNSIGNED      NOT NULL,
    placa         CHAR(7)           NOT NULL,
    marca         VARCHAR(40)       NOT NULL,
    modelo        VARCHAR(60)       NOT NULL,
    ano_modelo    SMALLINT UNSIGNED NOT NULL,
    padrao_placa  VARCHAR(10)       NOT NULL,             -- antigo / mercosul
    cliente_id    INT UNSIGNED      NOT NULL,
    atualizado_em DATETIME(6)       NOT NULL,
    CONSTRAINT uq_dim_veiculo_id UNIQUE (veiculo_id)
) ENGINE = InnoDB;

-- SCD tipo 2: cada mudança de atributo fecha a versão atual e abre outra.
-- O intervalo de vigência é semiaberto [valido_de, valido_ate).
CREATE TABLE dim_mecanico (
    mecanico_key   INT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
    mecanico_id    INT UNSIGNED NOT NULL,
    nome           VARCHAR(120) NOT NULL,
    especialidade  VARCHAR(60)  NOT NULL,
    ativo          BOOLEAN      NOT NULL,
    hash_atributos CHAR(64)     NOT NULL,
    valido_de      DATETIME(6)  NOT NULL,
    valido_ate     DATETIME(6)  NOT NULL DEFAULT '9999-12-31 00:00:00',
    atual          BOOLEAN      NOT NULL DEFAULT TRUE,
    CONSTRAINT uq_dim_mecanico_versao UNIQUE (mecanico_id, valido_de),
    CONSTRAINT ck_dim_mecanico_vigencia CHECK (valido_ate > valido_de),
    INDEX idx_dim_mecanico_atual (mecanico_id, atual)
) ENGINE = InnoDB;

CREATE TABLE dim_item (
    item_key       INT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
    tipo_item      ENUM ('servico', 'peca') NOT NULL,
    item_id        INT UNSIGNED   NOT NULL,
    codigo         VARCHAR(20)    NOT NULL,
    descricao      VARCHAR(120)   NOT NULL,
    categoria      VARCHAR(30)    NOT NULL,
    preco_lista    DECIMAL(10, 2) NOT NULL,
    hash_atributos CHAR(64)       NOT NULL,
    valido_de      DATETIME(6)    NOT NULL,
    valido_ate     DATETIME(6)    NOT NULL DEFAULT '9999-12-31 00:00:00',
    atual          BOOLEAN        NOT NULL DEFAULT TRUE,
    CONSTRAINT uq_dim_item_versao UNIQUE (tipo_item, item_id, valido_de),
    CONSTRAINT ck_dim_item_vigencia CHECK (valido_ate > valido_de),
    INDEX idx_dim_item_atual (tipo_item, item_id, atual)
) ENGINE = InnoDB;

-- ---------- Fatos ----------

CREATE TABLE fato_itens_os (
    os_id          INT UNSIGNED   NOT NULL,                -- dimensão degenerada
    tipo_item      ENUM ('servico', 'peca') NOT NULL,
    item_id        INT UNSIGNED   NOT NULL,
    data_key       INT UNSIGNED   NOT NULL,
    cliente_key    INT UNSIGNED   NOT NULL,
    veiculo_key    INT UNSIGNED   NOT NULL,
    mecanico_key   INT UNSIGNED   NOT NULL,
    item_key       INT UNSIGNED   NOT NULL,
    quantidade     SMALLINT UNSIGNED NOT NULL,
    preco_unitario DECIMAL(10, 2) NOT NULL,
    valor          DECIMAL(12, 2) NOT NULL,
    carregado_em   DATETIME(6)    NOT NULL,
    PRIMARY KEY (os_id, tipo_item, item_id),
    CONSTRAINT fk_fi_data     FOREIGN KEY (data_key)     REFERENCES dim_data (data_key),
    CONSTRAINT fk_fi_cliente  FOREIGN KEY (cliente_key)  REFERENCES dim_cliente (cliente_key),
    CONSTRAINT fk_fi_veiculo  FOREIGN KEY (veiculo_key)  REFERENCES dim_veiculo (veiculo_key),
    CONSTRAINT fk_fi_mecanico FOREIGN KEY (mecanico_key) REFERENCES dim_mecanico (mecanico_key),
    CONSTRAINT fk_fi_item     FOREIGN KEY (item_key)     REFERENCES dim_item (item_key)
) ENGINE = InnoDB;

-- Snapshot acumulado: uma linha por OS, atualizada conforme ela avança
CREATE TABLE fato_ordens (
    os_id               INT UNSIGNED   PRIMARY KEY,
    data_abertura_key   INT UNSIGNED   NOT NULL,
    data_conclusao_key  INT UNSIGNED   NULL,
    cliente_key         INT UNSIGNED   NOT NULL,
    veiculo_key         INT UNSIGNED   NOT NULL,
    mecanico_key        INT UNSIGNED   NOT NULL,
    status              ENUM ('aberta', 'em_andamento', 'concluida', 'cancelada') NOT NULL,
    km_entrada          INT UNSIGNED   NOT NULL,
    qtd_servicos        SMALLINT UNSIGNED NOT NULL,
    qtd_pecas           SMALLINT UNSIGNED NOT NULL,
    valor_servicos      DECIMAL(10, 2) NOT NULL,
    valor_pecas         DECIMAL(10, 2) NOT NULL,
    valor_total         DECIMAL(10, 2) NOT NULL,
    horas_ate_conclusao DECIMAL(8, 2)  NULL,
    atualizado_em       DATETIME(6)    NOT NULL,
    CONSTRAINT fk_fo_abertura  FOREIGN KEY (data_abertura_key)  REFERENCES dim_data (data_key),
    CONSTRAINT fk_fo_conclusao FOREIGN KEY (data_conclusao_key) REFERENCES dim_data (data_key),
    CONSTRAINT fk_fo_cliente   FOREIGN KEY (cliente_key)        REFERENCES dim_cliente (cliente_key),
    CONSTRAINT fk_fo_veiculo   FOREIGN KEY (veiculo_key)        REFERENCES dim_veiculo (veiculo_key),
    CONSTRAINT fk_fo_mecanico  FOREIGN KEY (mecanico_key)       REFERENCES dim_mecanico (mecanico_key),
    INDEX idx_fo_status (status)
) ENGINE = InnoDB;

-- Snapshot periódico: saldo de cada peça no último dia de cada mês
CREATE TABLE fato_estoque_mensal (
    mes_key       INT UNSIGNED   NOT NULL,                -- data_key do último dia do mês
    peca_id       INT UNSIGNED   NOT NULL,
    item_key      INT UNSIGNED   NOT NULL,
    entradas      INT            NOT NULL,
    saidas        INT            NOT NULL,
    saldo_fim     INT            NOT NULL,
    valor_estoque DECIMAL(12, 2) NOT NULL,
    abaixo_minimo BOOLEAN        NOT NULL,
    PRIMARY KEY (mes_key, peca_id),
    CONSTRAINT fk_fe_mes  FOREIGN KEY (mes_key)  REFERENCES dim_data (data_key),
    CONSTRAINT fk_fe_item FOREIGN KEY (item_key) REFERENCES dim_item (item_key)
) ENGINE = InnoDB;

-- ---------- Controle da carga ----------

CREATE TABLE etl_execucoes (
    id                   INT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
    iniciada_em          DATETIME(6)  NOT NULL,
    finalizada_em        DATETIME(6)  NULL,
    status               ENUM ('executando', 'sucesso', 'erro') NOT NULL DEFAULT 'executando',
    novas_versoes_dim    INT          NULL,
    itens_inseridos      INT          NULL,
    ordens_no_snapshot   INT          NULL,
    meses_estoque        INT          NULL,
    mensagem             VARCHAR(512) NULL
) ENGINE = InnoDB;

-- ---------- Staging: a origem já no formato das dimensões ----------

CREATE OR REPLACE VIEW stg_mecanicos AS
SELECT m.id AS mecanico_id,
       m.nome,
       m.especialidade,
       m.ativo,
       SHA2(CONCAT_WS('|', m.nome, m.especialidade, m.ativo), 256) AS hash_atributos
  FROM oficina.mecanicos m;

CREATE OR REPLACE VIEW stg_itens AS
SELECT x.*,
       SHA2(CONCAT_WS('|', x.codigo, x.descricao, x.categoria, x.preco_lista), 256) AS hash_atributos
  FROM (SELECT 'servico'                         AS tipo_item,
               s.id                              AS item_id,
               CONCAT('SRV-', LPAD(s.id, 3, '0')) AS codigo,
               s.descricao,
               'mao de obra'                     AS categoria,
               s.preco                           AS preco_lista
          FROM oficina.servicos s
        UNION ALL
        SELECT 'peca',
               p.id,
               p.codigo,
               p.descricao,
               -- Família da peça pelo prefixo do código (FLT-, OL-, PNE-...)
               CASE SUBSTRING_INDEX(p.codigo, '-', 1)
                   WHEN 'FLT' THEN 'filtros'
                   WHEN 'OL'  THEN 'lubrificantes'
                   WHEN 'FLD' THEN 'fluidos'
                   WHEN 'ADT' THEN 'fluidos'
                   WHEN 'PST' THEN 'freios'
                   WHEN 'DSC' THEN 'freios'
                   WHEN 'AMT' THEN 'suspensao'
                   WHEN 'PNE' THEN 'pneus'
                   WHEN 'BAT' THEN 'eletrica'
                   WHEN 'LMP' THEN 'eletrica'
                   WHEN 'VLA' THEN 'motor'
                   WHEN 'COR' THEN 'motor'
                   ELSE 'outros'
               END,
               p.preco
          FROM oficina.pecas p) x;

DELIMITER //

-- ---------- Calendário ----------

CREATE PROCEDURE sp_gerar_calendario(IN p_de DATE, IN p_ate DATE)
BEGIN
    IF p_de IS NULL OR p_ate IS NULL OR p_ate < p_de THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Intervalo do calendario invalido';
    END IF;

    SET SESSION max_recursive_iterations = GREATEST(DATEDIFF(p_ate, p_de) + 10, 1000);

    INSERT IGNORE INTO dim_data
    WITH RECURSIVE dias AS (
        SELECT p_de AS d
        UNION ALL
        SELECT d + INTERVAL 1 DAY FROM dias WHERE d < p_ate
    ),
    base AS (
        SELECT d,
               CASE DATE_FORMAT(d, '%m-%d')
                   WHEN '01-01' THEN 'Confraternizacao Universal'
                   WHEN '04-21' THEN 'Tiradentes'
                   WHEN '05-01' THEN 'Dia do Trabalho'
                   WHEN '09-07' THEN 'Independencia'
                   WHEN '10-12' THEN 'Nossa Senhora Aparecida'
                   WHEN '11-02' THEN 'Finados'
                   WHEN '11-15' THEN 'Proclamacao da Republica'
                   WHEN '11-20' THEN 'Consciencia Negra'
                   WHEN '12-25' THEN 'Natal'
               END AS feriado
          FROM dias
    )
    SELECT DATE_FORMAT(d, '%Y%m%d') + 0,
           d,
           YEAR(d),
           QUARTER(d),
           MONTH(d),
           ELT(MONTH(d), 'janeiro', 'fevereiro', 'marco', 'abril', 'maio', 'junho', 'julho',
               'agosto', 'setembro', 'outubro', 'novembro', 'dezembro'),
           DATE_FORMAT(d, '%Y-%m'),
           DAY(d),
           WEEKDAY(d) + 1,
           ELT(WEEKDAY(d) + 1, 'segunda', 'terca', 'quarta', 'quinta', 'sexta', 'sabado', 'domingo'),
           WEEKDAY(d) >= 5,
           feriado,
           WEEKDAY(d) < 5 AND feriado IS NULL,
           d = LAST_DAY(d)
      FROM base;
END //

-- ---------- Dimensões ----------

CREATE PROCEDURE sp_carregar_dimensoes(IN p_agora DATETIME(6), OUT p_novas_versoes INT)
BEGIN
    DECLARE v_fechadas INT DEFAULT 0;

    -- SCD 1: clientes e veículos são sobrescritos
    INSERT INTO dim_cliente (cliente_id, nome, cpf_mascarado, dominio_email, cliente_desde, atualizado_em)
    SELECT c.id,
           c.nome,
           CONCAT('***.***.***-', RIGHT(c.cpf, 2)),
           SUBSTRING_INDEX(c.email, '@', -1),
           DATE(c.criado_em),
           p_agora
      FROM oficina.clientes c
    ON DUPLICATE KEY UPDATE
           nome          = VALUES(nome),
           cpf_mascarado = VALUES(cpf_mascarado),
           dominio_email = VALUES(dominio_email),
           atualizado_em = IF(dim_cliente.nome <=> VALUES(nome)
                              AND dim_cliente.dominio_email <=> VALUES(dominio_email),
                              dim_cliente.atualizado_em, VALUES(atualizado_em));

    INSERT INTO dim_veiculo (veiculo_id, placa, marca, modelo, ano_modelo, padrao_placa, cliente_id, atualizado_em)
    SELECT v.id,
           v.placa,
           v.marca,
           v.modelo,
           v.ano,
           IF(SUBSTRING(v.placa, 5, 1) REGEXP '[A-Z]', 'mercosul', 'antigo'),
           v.cliente_id,
           p_agora
      FROM oficina.veiculos v
    ON DUPLICATE KEY UPDATE
           placa         = VALUES(placa),
           marca         = VALUES(marca),
           modelo        = VALUES(modelo),
           ano_modelo    = VALUES(ano_modelo),
           padrao_placa  = VALUES(padrao_placa),
           cliente_id    = VALUES(cliente_id),
           atualizado_em = VALUES(atualizado_em);

    -- SCD 2, passo 1: fecha a versão atual de quem mudou
    UPDATE dim_mecanico d
      JOIN stg_mecanicos s ON s.mecanico_id = d.mecanico_id
       SET d.valido_ate = p_agora,
           d.atual      = FALSE
     WHERE d.atual
       AND d.hash_atributos <> s.hash_atributos;
    SET v_fechadas = v_fechadas + ROW_COUNT();

    UPDATE dim_item d
      JOIN stg_itens s ON s.tipo_item = d.tipo_item AND s.item_id = d.item_id
       SET d.valido_ate = p_agora,
           d.atual      = FALSE
     WHERE d.atual
       AND d.hash_atributos <> s.hash_atributos;
    SET v_fechadas = v_fechadas + ROW_COUNT();

    -- SCD 2, passo 2: abre versão para quem não tem versão atual (novo ou
    -- recém-fechado). A primeira versão vale desde sempre, para que fatos
    -- antigos sempre encontrem uma versão vigente.
    INSERT INTO dim_mecanico (mecanico_id, nome, especialidade, ativo, hash_atributos, valido_de)
    SELECT s.mecanico_id, s.nome, s.especialidade, s.ativo, s.hash_atributos,
           IF(EXISTS (SELECT 1 FROM dim_mecanico h WHERE h.mecanico_id = s.mecanico_id),
              p_agora, '1900-01-01')
      FROM stg_mecanicos s
     WHERE NOT EXISTS (SELECT 1 FROM dim_mecanico d WHERE d.mecanico_id = s.mecanico_id AND d.atual);

    INSERT INTO dim_item (tipo_item, item_id, codigo, descricao, categoria, preco_lista, hash_atributos, valido_de)
    SELECT s.tipo_item, s.item_id, s.codigo, s.descricao, s.categoria, s.preco_lista, s.hash_atributos,
           IF(EXISTS (SELECT 1 FROM dim_item h WHERE h.tipo_item = s.tipo_item AND h.item_id = s.item_id),
              p_agora, '1900-01-01')
      FROM stg_itens s
     WHERE NOT EXISTS (SELECT 1 FROM dim_item d
                        WHERE d.tipo_item = s.tipo_item AND d.item_id = s.item_id AND d.atual);

    SET p_novas_versoes = v_fechadas;
END //

-- ---------- Fatos ----------

CREATE PROCEDURE sp_carregar_fatos(IN p_agora DATETIME(6), OUT p_itens INT, OUT p_ordens INT, OUT p_meses INT)
BEGIN
    -- OS concluída é imutável (garantido por trigger na origem), então basta
    -- trazer as que ainda não estão no fato: incremental e idempotente,
    -- inclusive para OS com data de conclusão retroativa.
    INSERT INTO fato_itens_os (os_id, tipo_item, item_id, data_key, cliente_key, veiculo_key,
                               mecanico_key, item_key, quantidade, preco_unitario, valor, carregado_em)
    SELECT x.os_id,
           x.tipo_item,
           x.item_id,
           DATE_FORMAT(os.concluida_em, '%Y%m%d') + 0,
           dc.cliente_key,
           dv.veiculo_key,
           dm.mecanico_key,
           di.item_key,
           x.quantidade,
           x.preco_unitario,
           x.quantidade * x.preco_unitario,
           p_agora
      FROM (SELECT os_id, 'servico' AS tipo_item, servico_id AS item_id, quantidade, preco_unitario
              FROM oficina.os_servicos
            UNION ALL
            SELECT os_id, 'peca', peca_id, quantidade, preco_unitario
              FROM oficina.os_pecas) x
      JOIN oficina.ordens_servico os ON os.id = x.os_id AND os.status = 'concluida'
      JOIN oficina.veiculos v        ON v.id = os.veiculo_id
      JOIN dim_cliente dc            ON dc.cliente_id = v.cliente_id
      JOIN dim_veiculo dv            ON dv.veiculo_id = os.veiculo_id
      -- Versão do mecânico vigente na abertura e do item vigente na conclusão
      JOIN dim_mecanico dm           ON dm.mecanico_id = os.mecanico_id
                                    AND os.aberta_em >= dm.valido_de AND os.aberta_em < dm.valido_ate
      JOIN dim_item di               ON di.tipo_item = x.tipo_item AND di.item_id = x.item_id
                                    AND os.concluida_em >= di.valido_de AND os.concluida_em < di.valido_ate
     WHERE NOT EXISTS (SELECT 1 FROM fato_itens_os f WHERE f.os_id = x.os_id);
    SET p_itens = ROW_COUNT();

    -- Snapshot acumulado: OS ainda em aberto mudam; o upsert as acompanha
    INSERT INTO fato_ordens (os_id, data_abertura_key, data_conclusao_key, cliente_key, veiculo_key,
                             mecanico_key, status, km_entrada, qtd_servicos, qtd_pecas, valor_servicos,
                             valor_pecas, valor_total, horas_ate_conclusao, atualizado_em)
    SELECT os.id,
           DATE_FORMAT(os.aberta_em, '%Y%m%d') + 0,
           DATE_FORMAT(os.concluida_em, '%Y%m%d') + 0,
           dc.cliente_key,
           dv.veiculo_key,
           dm.mecanico_key,
           os.status,
           os.km_entrada,
           (SELECT COUNT(*) FROM oficina.os_servicos s WHERE s.os_id = os.id),
           (SELECT COUNT(*) FROM oficina.os_pecas p WHERE p.os_id = os.id),
           os.valor_servicos,
           os.valor_pecas,
           os.valor_total,
           ROUND(TIMESTAMPDIFF(MINUTE, os.aberta_em, os.concluida_em) / 60, 2),
           p_agora
      FROM oficina.ordens_servico os
      JOIN oficina.veiculos v ON v.id = os.veiculo_id
      JOIN dim_cliente dc     ON dc.cliente_id = v.cliente_id
      JOIN dim_veiculo dv     ON dv.veiculo_id = os.veiculo_id
      JOIN dim_mecanico dm    ON dm.mecanico_id = os.mecanico_id
                             AND os.aberta_em >= dm.valido_de AND os.aberta_em < dm.valido_ate
    ON DUPLICATE KEY UPDATE
           data_conclusao_key  = VALUES(data_conclusao_key),
           status              = VALUES(status),
           qtd_servicos        = VALUES(qtd_servicos),
           qtd_pecas           = VALUES(qtd_pecas),
           valor_servicos      = VALUES(valor_servicos),
           valor_pecas         = VALUES(valor_pecas),
           valor_total         = VALUES(valor_total),
           horas_ate_conclusao = VALUES(horas_ate_conclusao),
           atualizado_em       = IF(fato_ordens.status = VALUES(status)
                                    AND fato_ordens.valor_total = VALUES(valor_total),
                                    fato_ordens.atualizado_em, VALUES(atualizado_em));
    SET p_ordens = (SELECT COUNT(*) FROM fato_ordens);

    -- Snapshot periódico de estoque, recalculado por inteiro (é pequeno):
    -- saldo no fim do mês = saldo atual - tudo o que se movimentou depois
    DELETE FROM fato_estoque_mensal;
    INSERT INTO fato_estoque_mensal (mes_key, peca_id, item_key, entradas, saidas, saldo_fim,
                                     valor_estoque, abaixo_minimo)
    SELECT d.data_key,
           p.id,
           di.item_key,
           COALESCE(SUM(IF(m.tipo = 'entrada' AND m.criado_em >= d.data - INTERVAL (DAY(d.data) - 1) DAY
                           AND m.criado_em < d.data + INTERVAL 1 DAY, m.quantidade, 0)), 0),
           COALESCE(SUM(IF(m.tipo = 'saida' AND m.criado_em >= d.data - INTERVAL (DAY(d.data) - 1) DAY
                           AND m.criado_em < d.data + INTERVAL 1 DAY, m.quantidade, 0)), 0),
           p.estoque - COALESCE(SUM(IF(m.criado_em >= d.data + INTERVAL 1 DAY,
                                       IF(m.tipo = 'entrada', m.quantidade, -m.quantidade), 0)), 0),
           0,
           FALSE
      FROM dim_data d
      CROSS JOIN oficina.pecas p
      JOIN dim_item di ON di.tipo_item = 'peca' AND di.item_id = p.id AND di.atual
      LEFT JOIN oficina.movimentacoes_estoque m ON m.peca_id = p.id
     WHERE d.fim_do_mes
       AND d.data >= (SELECT LAST_DAY(MIN(criado_em)) FROM oficina.movimentacoes_estoque)
       AND d.data <= LAST_DAY(p_agora)
     GROUP BY d.data_key, d.data, p.id, p.estoque, di.item_key;

    UPDATE fato_estoque_mensal f
      JOIN oficina.pecas p ON p.id = f.peca_id
      JOIN dim_item di     ON di.item_key = f.item_key
       SET f.valor_estoque = f.saldo_fim * di.preco_lista,
           f.abaixo_minimo = f.saldo_fim < p.estoque_minimo;
    SET p_meses = (SELECT COUNT(DISTINCT mes_key) FROM fato_estoque_mensal);
END //

-- Diferença de receita entre a origem e o DW (0 = reconciliado)
CREATE FUNCTION fn_diferenca_receita()
RETURNS DECIMAL(12, 2)
NOT DETERMINISTIC
READS SQL DATA
BEGIN
    RETURN (SELECT COALESCE(SUM(valor_total), 0) FROM oficina.ordens_servico WHERE status = 'concluida')
         - (SELECT COALESCE(SUM(valor), 0) FROM fato_itens_os);
END //

-- ---------- Orquestração ----------

CREATE PROCEDURE sp_carregar_dw()
BEGIN
    DECLARE v_execucao INT UNSIGNED;
    DECLARE v_agora DATETIME(6) DEFAULT NOW(6);
    DECLARE v_versoes, v_itens, v_ordens, v_meses INT;
    DECLARE v_msg VARCHAR(512);

    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        GET DIAGNOSTICS CONDITION 1 v_msg = MESSAGE_TEXT;
        ROLLBACK;
        UPDATE etl_execucoes
           SET status = 'erro', finalizada_em = NOW(6), mensagem = v_msg
         WHERE id = v_execucao;
        RESIGNAL;
    END;

    -- O registro da execução é gravado fora da transação: sobrevive a um ROLLBACK
    INSERT INTO etl_execucoes (iniciada_em) VALUES (v_agora);
    SET v_execucao = LAST_INSERT_ID();

    -- Calendário do primeiro registro até o fim do ano seguinte
    CALL sp_gerar_calendario(
        LEAST(COALESCE((SELECT DATE(MIN(aberta_em)) FROM oficina.ordens_servico), CURRENT_DATE),
              COALESCE((SELECT DATE(MIN(criado_em)) FROM oficina.movimentacoes_estoque), CURRENT_DATE),
              MAKEDATE(YEAR(CURRENT_DATE), 1)),
        MAKEDATE(YEAR(CURRENT_DATE) + 2, 1) - INTERVAL 1 DAY);

    START TRANSACTION;
        CALL sp_carregar_dimensoes(v_agora, v_versoes);
        CALL sp_carregar_fatos(v_agora, v_itens, v_ordens, v_meses);

        -- Portão de qualidade: só confirma se o DW reconciliar com a origem
        IF fn_diferenca_receita() <> 0 THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Carga do DW nao reconcilia com a receita da origem';
        END IF;
        IF v_ordens <> (SELECT COUNT(*) FROM oficina.ordens_servico) THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Carga do DW nao reconcilia com a quantidade de OS';
        END IF;
    COMMIT;

    UPDATE etl_execucoes
       SET status = 'sucesso',
           finalizada_em = NOW(6),
           novas_versoes_dim = v_versoes,
           itens_inseridos = v_itens,
           ordens_no_snapshot = v_ordens,
           meses_estoque = v_meses
     WHERE id = v_execucao;
END //

DELIMITER ;

-- Carga inicial com os dados de exemplo
CALL sp_carregar_dw();
