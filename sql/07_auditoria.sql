-- =============================================================
-- Trilha de auditoria
--   * auditoria: quem mudou o quê (antes e depois em JSON) nos
--     cadastros: preços, catálogo, clientes e mecânicos
--   * os_status_historico: cada mudança de status de uma OS, base
--     para medir tempo em cada etapa
-- USER() grava quem chamou de fato, mesmo dentro de procedures
-- SQL SECURITY DEFINER (CURRENT_USER() seria o dono da procedure)
-- =============================================================

USE oficina;

CREATE TABLE auditoria (
    id          BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
    tabela      VARCHAR(64)  NOT NULL,
    registro_id INT UNSIGNED NOT NULL,
    operacao    ENUM ('INSERT', 'UPDATE', 'DELETE') NOT NULL,
    antes       JSON         NULL,
    depois      JSON         NULL,
    usuario     VARCHAR(160) NOT NULL,
    criado_em   DATETIME(6)  NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
    CONSTRAINT ck_auditoria_antes  CHECK (antes IS NULL OR JSON_VALID(antes)),
    CONSTRAINT ck_auditoria_depois CHECK (depois IS NULL OR JSON_VALID(depois)),
    INDEX idx_auditoria_registro (tabela, registro_id, criado_em),
    INDEX idx_auditoria_data (criado_em)
) ENGINE = InnoDB;

CREATE TABLE os_status_historico (
    id              BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
    os_id           INT UNSIGNED NOT NULL,
    status_anterior ENUM ('aberta', 'em_andamento', 'concluida', 'cancelada') NULL,
    status_novo     ENUM ('aberta', 'em_andamento', 'concluida', 'cancelada') NOT NULL,
    alterado_em     DATETIME(6)  NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
    usuario         VARCHAR(160) NOT NULL,
    origem          ENUM ('trigger', 'reconstruido') NOT NULL DEFAULT 'trigger',
    CONSTRAINT fk_hist_os FOREIGN KEY (os_id) REFERENCES ordens_servico (id),
    INDEX idx_hist_os (os_id, alterado_em)
) ENGINE = InnoDB;

-- O histórico das OS que já existiam é reconstruído a partir das datas
-- de abertura e conclusão (as etapas intermediárias não têm data)
INSERT INTO os_status_historico (os_id, status_anterior, status_novo, alterado_em, usuario, origem)
SELECT id, NULL, 'aberta', aberta_em, 'carga inicial', 'reconstruido'
  FROM ordens_servico
UNION ALL
SELECT id, 'em_andamento', 'concluida', concluida_em, 'carga inicial', 'reconstruido'
  FROM ordens_servico
 WHERE status = 'concluida';

DELIMITER //

-- ---------- Preços e catálogo ----------

CREATE TRIGGER trg_pecas_ai_auditoria AFTER INSERT ON pecas
FOR EACH ROW
BEGIN
    INSERT INTO auditoria (tabela, registro_id, operacao, depois, usuario)
    VALUES ('pecas', NEW.id, 'INSERT',
            JSON_OBJECT('codigo', NEW.codigo, 'descricao', NEW.descricao, 'preco', NEW.preco,
                        'estoque_minimo', NEW.estoque_minimo),
            USER());
END //

-- O saldo (estoque) muda a cada OS e já tem o razão em movimentacoes_estoque:
-- aqui só entram os campos cadastrais
CREATE TRIGGER trg_pecas_au_auditoria AFTER UPDATE ON pecas
FOR EACH ROW
BEGIN
    IF NOT (NEW.codigo <=> OLD.codigo AND NEW.descricao <=> OLD.descricao
            AND NEW.preco <=> OLD.preco AND NEW.estoque_minimo <=> OLD.estoque_minimo) THEN
        INSERT INTO auditoria (tabela, registro_id, operacao, antes, depois, usuario)
        VALUES ('pecas', NEW.id, 'UPDATE',
                JSON_OBJECT('codigo', OLD.codigo, 'descricao', OLD.descricao, 'preco', OLD.preco,
                            'estoque_minimo', OLD.estoque_minimo),
                JSON_OBJECT('codigo', NEW.codigo, 'descricao', NEW.descricao, 'preco', NEW.preco,
                            'estoque_minimo', NEW.estoque_minimo),
                USER());
    END IF;
END //

CREATE TRIGGER trg_pecas_ad_auditoria AFTER DELETE ON pecas
FOR EACH ROW
BEGIN
    INSERT INTO auditoria (tabela, registro_id, operacao, antes, usuario)
    VALUES ('pecas', OLD.id, 'DELETE',
            JSON_OBJECT('codigo', OLD.codigo, 'descricao', OLD.descricao, 'preco', OLD.preco,
                        'estoque', OLD.estoque),
            USER());
END //

CREATE TRIGGER trg_servicos_au_auditoria AFTER UPDATE ON servicos
FOR EACH ROW
BEGIN
    IF NOT (NEW.descricao <=> OLD.descricao AND NEW.preco <=> OLD.preco
            AND NEW.tempo_estimado_min <=> OLD.tempo_estimado_min) THEN
        INSERT INTO auditoria (tabela, registro_id, operacao, antes, depois, usuario)
        VALUES ('servicos', NEW.id, 'UPDATE',
                JSON_OBJECT('descricao', OLD.descricao, 'preco', OLD.preco,
                            'tempo_estimado_min', OLD.tempo_estimado_min),
                JSON_OBJECT('descricao', NEW.descricao, 'preco', NEW.preco,
                            'tempo_estimado_min', NEW.tempo_estimado_min),
                USER());
    END IF;
END //

-- ---------- Pessoas ----------

CREATE TRIGGER trg_clientes_au_auditoria AFTER UPDATE ON clientes
FOR EACH ROW
BEGIN
    IF NOT (NEW.nome <=> OLD.nome AND NEW.cpf <=> OLD.cpf
            AND NEW.telefone <=> OLD.telefone AND NEW.email <=> OLD.email) THEN
        INSERT INTO auditoria (tabela, registro_id, operacao, antes, depois, usuario)
        VALUES ('clientes', NEW.id, 'UPDATE',
                JSON_OBJECT('nome', OLD.nome, 'cpf', OLD.cpf, 'telefone', OLD.telefone, 'email', OLD.email),
                JSON_OBJECT('nome', NEW.nome, 'cpf', NEW.cpf, 'telefone', NEW.telefone, 'email', NEW.email),
                USER());
    END IF;
END //

CREATE TRIGGER trg_mecanicos_au_auditoria AFTER UPDATE ON mecanicos
FOR EACH ROW
BEGIN
    IF NOT (NEW.nome <=> OLD.nome AND NEW.especialidade <=> OLD.especialidade AND NEW.ativo <=> OLD.ativo) THEN
        INSERT INTO auditoria (tabela, registro_id, operacao, antes, depois, usuario)
        VALUES ('mecanicos', NEW.id, 'UPDATE',
                JSON_OBJECT('nome', OLD.nome, 'especialidade', OLD.especialidade, 'ativo', IF(OLD.ativo, JSON_EXTRACT('true', '$'), JSON_EXTRACT('false', '$'))),
                JSON_OBJECT('nome', NEW.nome, 'especialidade', NEW.especialidade, 'ativo', IF(NEW.ativo, JSON_EXTRACT('true', '$'), JSON_EXTRACT('false', '$'))),
                USER());
    END IF;
END //

-- ---------- Ciclo de vida da OS ----------

CREATE TRIGGER trg_os_ai_historico AFTER INSERT ON ordens_servico
FOR EACH ROW
BEGIN
    INSERT INTO os_status_historico (os_id, status_anterior, status_novo, usuario)
    VALUES (NEW.id, NULL, NEW.status, USER());
END //

CREATE TRIGGER trg_os_au_historico AFTER UPDATE ON ordens_servico
FOR EACH ROW
BEGIN
    IF NEW.status <> OLD.status THEN
        INSERT INTO os_status_historico (os_id, status_anterior, status_novo, usuario)
        VALUES (NEW.id, OLD.status, NEW.status, USER());
    END IF;
END //

DELIMITER ;

-- Histórico de preço de lista reconstruído da auditoria (para a operação;
-- no DW o mesmo histórico está em dim_item)
CREATE OR REPLACE VIEW vw_historico_precos AS
SELECT a.tabela,
       a.registro_id,
       JSON_VALUE(a.depois, '$.descricao')                        AS item,
       CAST(JSON_VALUE(a.antes, '$.preco') AS DECIMAL(10, 2))     AS preco_anterior,
       CAST(JSON_VALUE(a.depois, '$.preco') AS DECIMAL(10, 2))    AS preco_novo,
       ROUND(100 * (JSON_VALUE(a.depois, '$.preco') / JSON_VALUE(a.antes, '$.preco') - 1), 1) AS reajuste_pct,
       a.usuario,
       a.criado_em
  FROM auditoria a
 WHERE a.operacao = 'UPDATE'
   AND a.tabela IN ('pecas', 'servicos')
   AND NOT (JSON_VALUE(a.antes, '$.preco') <=> JSON_VALUE(a.depois, '$.preco'));
