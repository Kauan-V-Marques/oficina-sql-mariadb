-- =============================================================
-- Testes de operação: trilha de auditoria, histórico de status,
-- fechamento mensal e trava de período.
-- Rodar depois de testes.sql e testes_dw.sql
-- =============================================================

USE oficina;

SET @testes = 0;

DELIMITER //

CREATE PROCEDURE assert_igual(IN p_descricao VARCHAR(200), IN p_esperado VARCHAR(100), IN p_obtido VARCHAR(100))
BEGIN
    DECLARE v_msg VARCHAR(512);
    IF NOT (p_esperado <=> p_obtido) THEN
        SET v_msg = CONCAT('FALHOU: ', p_descricao, ' (esperado ', COALESCE(p_esperado, 'NULL'),
                           ', obtido ', COALESCE(p_obtido, 'NULL'), ')');
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_msg;
    END IF;
    SET @testes = @testes + 1;
    SELECT CONCAT('ok  ', p_descricao) AS resultado;
END //

CREATE PROCEDURE assert_erro(IN p_descricao VARCHAR(200), IN p_sql TEXT, IN p_trecho VARCHAR(200))
BEGIN
    DECLARE v_erro VARCHAR(512) DEFAULT NULL;
    DECLARE v_msg VARCHAR(512);
    DECLARE CONTINUE HANDLER FOR SQLEXCEPTION
        GET DIAGNOSTICS CONDITION 1 v_erro = MESSAGE_TEXT;

    EXECUTE IMMEDIATE p_sql;

    IF v_erro IS NULL THEN
        SET v_msg = CONCAT('FALHOU: ', p_descricao, ' (o comando deveria ter falhado)');
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_msg;
    ELSEIF LOCATE(p_trecho, v_erro) = 0 THEN
        SET v_msg = CONCAT('FALHOU: ', p_descricao, ' (erro inesperado: ', v_erro, ')');
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_msg;
    END IF;
    SET @testes = @testes + 1;
    SELECT CONCAT('ok  ', p_descricao) AS resultado;
END //

DELIMITER ;

-- ---------- Auditoria de cadastros ----------
SET @pastilha = (SELECT id FROM pecas WHERE codigo = 'PST-DIA-01');
SET @auditoria_antes = (SELECT COUNT(*) FROM auditoria);
UPDATE pecas SET preco = 199.90 WHERE id = @pastilha;
CALL assert_igual('reajuste de peca fica na auditoria', '1',
                  (SELECT COUNT(*) FROM auditoria WHERE tabela = 'pecas' AND registro_id = @pastilha
                      AND operacao = 'UPDATE'));
CALL assert_igual('auditoria guarda o preco anterior e o novo', '189.90 -> 199.90',
                  (SELECT CONCAT(JSON_VALUE(antes, '$.preco'), ' -> ', JSON_VALUE(depois, '$.preco'))
                     FROM auditoria WHERE tabela = 'pecas' AND registro_id = @pastilha ORDER BY id DESC LIMIT 1));
CALL assert_igual('auditoria registra quem alterou', '1',
                  (SELECT usuario = USER() FROM auditoria ORDER BY id DESC LIMIT 1));
CALL assert_igual('historico de precos calcula o reajuste', '5.3',
                  (SELECT reajuste_pct FROM vw_historico_precos
                    WHERE tabela = 'pecas' AND registro_id = @pastilha ORDER BY criado_em DESC LIMIT 1));

SET @auditoria_antes = (SELECT COUNT(*) FROM auditoria);
CALL sp_entrada_estoque(@pastilha, 2);
CALL assert_igual('movimento de estoque nao polui a auditoria (ja tem razao proprio)', @auditoria_antes,
                  (SELECT COUNT(*) FROM auditoria));
UPDATE pecas SET preco = preco WHERE id = @pastilha;
CALL assert_igual('update sem mudanca nao gera auditoria', @auditoria_antes,
                  (SELECT COUNT(*) FROM auditoria));

SET @reajustes_servico = (SELECT COUNT(*) FROM vw_historico_precos WHERE tabela = 'servicos' AND registro_id = 1);
UPDATE servicos SET tempo_estimado_min = tempo_estimado_min + 5 WHERE id = 1;
CALL assert_igual('mudanca no catalogo de servicos e auditada', 'servicos',
                  (SELECT tabela FROM auditoria ORDER BY id DESC LIMIT 1));
CALL assert_igual('mudanca so de tempo nao aparece no historico de precos', @reajustes_servico,
                  (SELECT COUNT(*) FROM vw_historico_precos WHERE tabela = 'servicos' AND registro_id = 1));
UPDATE servicos SET tempo_estimado_min = tempo_estimado_min - 5 WHERE id = 1;

UPDATE clientes SET telefone = '(15) 98888-0001' WHERE id = 1;
CALL assert_igual('alteracao de contato do cliente e auditada', '(15) 90000-0001 -> (15) 98888-0001',
                  (SELECT CONCAT(JSON_VALUE(antes, '$.telefone'), ' -> ', JSON_VALUE(depois, '$.telefone'))
                     FROM auditoria WHERE tabela = 'clientes' AND registro_id = 1 ORDER BY id DESC LIMIT 1));

UPDATE mecanicos SET ativo = FALSE WHERE id = 4;
CALL assert_igual('desativacao de mecanico e auditada como booleano', 'true -> false',
                  (SELECT CONCAT(JSON_EXTRACT(antes, '$.ativo'), ' -> ', JSON_EXTRACT(depois, '$.ativo'))
                     FROM auditoria WHERE tabela = 'mecanicos' AND registro_id = 4 ORDER BY id DESC LIMIT 1));
UPDATE mecanicos SET ativo = TRUE WHERE id = 4;

INSERT INTO pecas (codigo, descricao, preco, estoque, estoque_minimo) VALUES ('TESTE-AUD', 'Peca auditada', 12.50, 0, 0);
CALL assert_igual('cadastro de peca nova e auditado', 'INSERT|12.50',
                  (SELECT CONCAT(operacao, '|', JSON_VALUE(depois, '$.preco'))
                     FROM auditoria WHERE tabela = 'pecas' ORDER BY id DESC LIMIT 1));

-- ---------- Histórico de status da OS ----------
CALL assert_igual('toda OS tem o registro de abertura no historico', '0',
                  (SELECT COUNT(*) FROM ordens_servico os
                    WHERE NOT EXISTS (SELECT 1 FROM os_status_historico h
                                       WHERE h.os_id = os.id AND h.status_anterior IS NULL)));
CALL assert_igual('historico das OS de exemplo foi reconstruido', '1',
                  (SELECT COUNT(*) > 0 FROM os_status_historico WHERE origem = 'reconstruido'));

SET @os_em_andamento = (SELECT id FROM ordens_servico WHERE status = 'em_andamento' ORDER BY id LIMIT 1);
CALL sp_abrir_os('JWS5G12', 1, 20000, 'teste de historico', @os_h);
CALL sp_adicionar_servico(@os_h, 1, 1);
CALL sp_concluir_os(@os_h);
CALL assert_igual('historico guarda a sequencia de status da OS', 'aberta>em_andamento>concluida',
                  (SELECT GROUP_CONCAT(status_novo ORDER BY id SEPARATOR '>')
                     FROM os_status_historico WHERE os_id = @os_h));
CALL assert_igual('cada transicao guarda o status anterior', 'aberta',
                  (SELECT status_anterior FROM os_status_historico
                    WHERE os_id = @os_h AND status_novo = 'em_andamento'));

CALL sp_abrir_os('JWS5G12', 1, 20100, 'teste de cancelamento', @os_c);
CALL sp_cancelar_os(@os_c);
CALL assert_igual('cancelamento entra no historico', 'aberta>cancelada',
                  (SELECT GROUP_CONCAT(status_novo ORDER BY id SEPARATOR '>')
                     FROM os_status_historico WHERE os_id = @os_c));

-- ---------- Fechamento mensal ----------
CALL assert_igual('historico de exemplo vem fechado ate setembro', '9|2026-09',
                  (SELECT CONCAT(COUNT(*), '|', MAX(mes)) FROM fechamentos_mensais));
CALL assert_igual('fechamento de maio guarda a receita do mes', '3017.80',
                  (SELECT receita_total FROM fechamentos_mensais WHERE mes = '2026-05'));
CALL assert_igual('meses fechados conferem com os dados vivos', '0',
                  (SELECT COUNT(*) FROM vw_fechamentos WHERE diferenca_dados_vivos <> 0));
CALL assert_igual('estoque de fechamento confere com o snapshot do DW', '0',
                  (SELECT COUNT(*) FROM fechamentos_mensais f
                     JOIN (SELECT d.ano_mes, SUM(e.saldo_fim) AS unidades
                             FROM oficina_dw.fato_estoque_mensal e
                             JOIN oficina_dw.dim_data d ON d.data_key = e.mes_key
                            WHERE e.peca_id IN (SELECT id FROM pecas WHERE codigo NOT LIKE 'TESTE-%')
                            GROUP BY d.ano_mes) dw ON dw.ano_mes = f.mes
                    WHERE dw.unidades <> f.unidades_estoque));
CALL assert_igual('ultimo mes fechado', '2026-09', fn_ultimo_mes_fechado());

CALL assert_erro('mes em formato invalido e recusado', 'CALL sp_fechar_mes(''2026-13'')', 'invalido');
CALL assert_erro('mes corrente nao pode ser fechado',
                 'CALL sp_fechar_mes(DATE_FORMAT(CURRENT_DATE, ''%Y-%m''))', 'nao terminou');
CALL assert_erro('mes ja fechado nao fecha de novo', 'CALL sp_fechar_mes(''2026-05'')', 'ja esta fechado');
CALL assert_erro('meses fecham em ordem', 'CALL sp_fechar_mes(''2026-11'')', 'em ordem');
CALL assert_erro('OS do periodo em aberto impedem o fechamento', 'CALL sp_fechar_mes(''2026-10'')', 'em aberto');
CALL assert_igual('fechamento recusado nao deixa transacao aberta', '0', @@in_transaction);

-- ---------- Trava de período ----------
CALL assert_igual('data em mes fechado e reconhecida', '1', fn_periodo_fechado('2026-09-30 23:59:59'));
CALL assert_igual('data em mes aberto e reconhecida', '0', fn_periodo_fechado('2026-10-01 00:00:00'));
CALL assert_erro('OS nao pode ser aberta com data em periodo fechado',
                 'INSERT INTO ordens_servico (veiculo_id, mecanico_id, km_entrada, aberta_em) VALUES (1, 1, 99999, ''2026-05-10'')',
                 'Periodo ja fechado');
CALL assert_erro('OS nao pode ser concluida com data em periodo fechado',
                 CONCAT('UPDATE ordens_servico SET status = ''concluida'', concluida_em = ''2026-09-30 18:00'' WHERE id = ',
                        @os_em_andamento),
                 'Periodo ja fechado');
CALL assert_erro('movimentacao de estoque retroativa em periodo fechado e recusada',
                 'INSERT INTO movimentacoes_estoque (peca_id, tipo, quantidade, criado_em) VALUES (1, ''entrada'', 1, ''2026-03-01'')',
                 'Periodo ja fechado');
CALL assert_erro('movimentacao de periodo fechado nao pode ser alterada',
                 'UPDATE movimentacoes_estoque SET quantidade = quantidade + 1 WHERE criado_em < ''2026-02-01''',
                 'Periodo ja fechado');
CALL assert_erro('movimentacao nao pode ser empurrada para periodo fechado',
                 'UPDATE movimentacoes_estoque SET criado_em = ''2026-09-01'' WHERE criado_em >= ''2026-10-01'' LIMIT 1',
                 'Periodo ja fechado');

-- ---------- Reabertura ----------
CALL assert_erro('reabertura exige motivo', 'CALL sp_reabrir_mes(''2026-09'', ''curto'')', 'motivo');
CALL assert_erro('so o ultimo mes fechado pode ser reaberto',
                 'CALL sp_reabrir_mes(''2026-08'', ''ajuste de lancamento'')', 'ultimo mes');
CALL assert_erro('mes nao fechado nao pode ser reaberto',
                 'CALL sp_reabrir_mes(''2026-10'', ''ajuste de lancamento'')', 'nao esta fechado');
CALL sp_reabrir_mes('2026-09', 'ajuste de lancamento de teste');
CALL assert_igual('reabertura libera o periodo', '0', fn_periodo_fechado('2026-09-15'));
CALL assert_igual('reabertura fica auditada com o motivo', 'ajuste de lancamento de teste',
                  (SELECT JSON_VALUE(antes, '$.motivo_reabertura') FROM auditoria
                    WHERE tabela = 'fechamentos_mensais' ORDER BY id DESC LIMIT 1));
CALL sp_fechar_mes('2026-09');
CALL assert_igual('mes reaberto pode ser fechado de novo', '9|2026-09',
                  (SELECT CONCAT(COUNT(*), '|', MAX(mes)) FROM fechamentos_mensais));
CALL assert_igual('fechamento registra quem fechou', '1',
                  (SELECT fechado_por = USER() FROM fechamentos_mensais WHERE mes = '2026-09'));

DROP PROCEDURE assert_igual;
DROP PROCEDURE assert_erro;

SELECT CONCAT('Todos os ', @testes, ' testes de operacao passaram') AS resultado;
