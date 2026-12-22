-- =============================================================
-- Testes do data mart (oficina_dw): carga incremental, SCD tipo 1
-- e tipo 2, snapshots, calendário e portão de qualidade.
-- Rodar depois de testes.sql (aproveita a OS de teste criada lá)
-- =============================================================

USE oficina_dw;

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

-- ---------- Carga incremental ----------
CALL sp_carregar_dw();
CALL assert_igual('carga registrada com sucesso', 'sucesso',
                  (SELECT status FROM etl_execucoes ORDER BY id DESC LIMIT 1));
CALL assert_igual('receita do DW reconcilia com a origem', '0.00', fn_diferenca_receita());
CALL assert_igual('fato de itens tem as mesmas linhas da view analitica da origem',
                  (SELECT COUNT(*) FROM oficina.vw_fato_itens_os),
                  (SELECT COUNT(*) FROM fato_itens_os));
CALL assert_igual('snapshot de OS tem todas as ordens da origem',
                  (SELECT COUNT(*) FROM oficina.ordens_servico),
                  (SELECT COUNT(*) FROM fato_ordens));
CALL assert_igual('status do snapshot bate com a origem', '0',
                  (SELECT COUNT(*) FROM fato_ordens f
                     JOIN oficina.ordens_servico os ON os.id = f.os_id
                    WHERE f.status <> os.status OR f.valor_total <> os.valor_total));

CALL sp_carregar_dw();
CALL assert_igual('segunda carga sem mudancas nao insere itens (idempotente)', '0',
                  (SELECT itens_inseridos FROM etl_execucoes ORDER BY id DESC LIMIT 1));
CALL assert_igual('segunda carga sem mudancas nao cria versoes', '0',
                  (SELECT novas_versoes_dim FROM etl_execucoes ORDER BY id DESC LIMIT 1));
CALL assert_igual('nenhum item duplicado no fato', '0',
                  (SELECT COUNT(*) - COUNT(DISTINCT os_id, tipo_item, item_id) FROM fato_itens_os));

-- ---------- Dimensões SCD tipo 1 ----------
CALL assert_igual('CPF chega mascarado ao DW', '***.***.***-99',
                  (SELECT d.cpf_mascarado FROM dim_cliente d
                     JOIN oficina.clientes c ON c.id = d.cliente_id WHERE c.cpf = '99999999999'));
CALL assert_igual('nenhum CPF completo no DW', '0',
                  (SELECT COUNT(*) FROM dim_cliente WHERE cpf_mascarado REGEXP '[0-9]{3}'));
CALL assert_igual('placa Mercosul classificada', 'mercosul',
                  (SELECT padrao_placa FROM dim_veiculo WHERE placa = 'FRT2A31'));

UPDATE oficina.clientes SET nome = 'Cliente de Teste Renomeado' WHERE cpf = '99999999999';
CALL sp_carregar_dw();
CALL assert_igual('SCD 1 sobrescreve o nome do cliente', 'Cliente de Teste Renomeado',
                  (SELECT d.nome FROM dim_cliente d
                     JOIN oficina.clientes c ON c.id = d.cliente_id WHERE c.cpf = '99999999999'));
CALL assert_igual('SCD 1 nao cria linha nova', '1',
                  (SELECT COUNT(*) FROM dim_cliente d
                     JOIN oficina.clientes c ON c.id = d.cliente_id WHERE c.cpf = '99999999999'));

-- ---------- Dimensão de itens SCD tipo 2 (histórico de preço) ----------
SET @filtro = (SELECT id FROM oficina.pecas WHERE codigo = 'FLT-OL-01');
SET @versao_antiga = (SELECT item_key FROM dim_item WHERE tipo_item = 'peca' AND item_id = @filtro AND atual);
SET @fatos_antigos = (SELECT COUNT(*) FROM fato_itens_os WHERE item_key = @versao_antiga);

UPDATE oficina.pecas SET preco = 41.90 WHERE id = @filtro;
CALL sp_carregar_dw();
CALL assert_igual('reajuste cria uma nova versao do item', '2',
                  (SELECT COUNT(*) FROM dim_item WHERE tipo_item = 'peca' AND item_id = @filtro));
CALL assert_igual('apenas uma versao fica atual', '1',
                  (SELECT COUNT(*) FROM dim_item WHERE tipo_item = 'peca' AND item_id = @filtro AND atual));
CALL assert_igual('versao atual tem o preco novo', '41.90',
                  (SELECT preco_lista FROM dim_item WHERE tipo_item = 'peca' AND item_id = @filtro AND atual));
CALL assert_igual('versao antiga guarda o preco antigo', '38.90',
                  (SELECT preco_lista FROM dim_item WHERE item_key = @versao_antiga));
CALL assert_igual('versao antiga termina onde a nova comeca', '1',
                  (SELECT a.valido_ate = n.valido_de
                     FROM dim_item a JOIN dim_item n ON n.tipo_item = a.tipo_item AND n.item_id = a.item_id AND n.atual
                    WHERE a.item_key = @versao_antiga));
CALL assert_igual('fatos antigos continuam apontando para a versao antiga', @fatos_antigos,
                  (SELECT COUNT(*) FROM fato_itens_os WHERE item_key = @versao_antiga));
CALL assert_igual('carga registra a nova versao', '1',
                  (SELECT novas_versoes_dim FROM etl_execucoes ORDER BY id DESC LIMIT 1));

-- Uma OS concluída depois do reajuste usa a versão nova. A pausa garante que
-- a conclusão (DATETIME em segundos) caia depois do início da nova vigência.
DO SLEEP(1);
CALL oficina.sp_abrir_os('TST1A23', 1, 4000, 'teste do DW', @os_dw);
CALL sp_carregar_dw();
CALL assert_igual('OS aberta entra no snapshot acumulado como aberta', 'aberta',
                  (SELECT status FROM fato_ordens WHERE os_id = @os_dw));
CALL assert_igual('OS aberta ainda nao tem data de conclusao no snapshot', '1',
                  (SELECT data_conclusao_key IS NULL FROM fato_ordens WHERE os_id = @os_dw));
CALL assert_igual('OS aberta nao gera itens no fato', '0',
                  (SELECT COUNT(*) FROM fato_itens_os WHERE os_id = @os_dw));

CALL oficina.sp_adicionar_servico(@os_dw, 1, 1);
CALL oficina.sp_adicionar_peca(@os_dw, @filtro, 1);
CALL oficina.sp_concluir_os(@os_dw);
CALL sp_carregar_dw();
CALL assert_igual('snapshot acumulado acompanha a conclusao', 'concluida',
                  (SELECT status FROM fato_ordens WHERE os_id = @os_dw));
CALL assert_igual('snapshot ganha data de conclusao e horas de atendimento', '1',
                  (SELECT data_conclusao_key IS NOT NULL AND horas_ate_conclusao >= 0
                     FROM fato_ordens WHERE os_id = @os_dw));
CALL assert_igual('OS concluida apos o reajuste usa a versao nova do item', '1',
                  (SELECT f.item_key = d.item_key
                     FROM fato_itens_os f
                     JOIN dim_item d ON d.tipo_item = 'peca' AND d.item_id = @filtro AND d.atual
                    WHERE f.os_id = @os_dw AND f.tipo_item = 'peca'));
CALL assert_igual('valor do item no fato usa o preco do dia', '41.90',
                  (SELECT valor FROM fato_itens_os WHERE os_id = @os_dw AND tipo_item = 'peca'));
CALL assert_igual('carga incremental traz so os itens da OS nova', '2',
                  (SELECT itens_inseridos FROM etl_execucoes ORDER BY id DESC LIMIT 1));

-- ---------- Dimensão de mecânicos SCD tipo 2 ----------
SET @mec_versao_antiga = (SELECT mecanico_key FROM dim_mecanico WHERE mecanico_id = 3 AND atual);
UPDATE oficina.mecanicos SET especialidade = 'Eletrica e injecao' WHERE id = 3;
CALL sp_carregar_dw();
UPDATE oficina.mecanicos SET especialidade = 'Eletrica' WHERE id = 3;
CALL sp_carregar_dw();
CALL assert_igual('cada mudanca do mecanico gera uma versao', '3',
                  (SELECT COUNT(*) FROM dim_mecanico WHERE mecanico_id = 3));
CALL assert_igual('vigencias do mecanico nao tem buraco nem sobreposicao', '0',
                  (SELECT COUNT(*) FROM (
                       SELECT valido_de, LAG(valido_ate) OVER (ORDER BY valido_de) AS fim_anterior
                         FROM dim_mecanico WHERE mecanico_id = 3) t
                    WHERE fim_anterior IS NOT NULL AND fim_anterior <> valido_de));
CALL assert_igual('fatos historicos do mecanico mantem a especialidade da epoca', '0',
                  (SELECT COUNT(*) FROM fato_ordens f
                     JOIN dim_mecanico d ON d.mecanico_key = f.mecanico_key
                    WHERE d.mecanico_id = 3 AND f.mecanico_key <> @mec_versao_antiga));
CALL assert_igual('toda versao de mecanico e de item tem vigencia positiva', '0',
                  (SELECT (SELECT COUNT(*) FROM dim_mecanico WHERE valido_ate <= valido_de)
                        + (SELECT COUNT(*) FROM dim_item WHERE valido_ate <= valido_de)));

-- ---------- Calendário ----------
CALL assert_igual('calendario nao tem dias faltando', '0',
                  (SELECT DATEDIFF(MAX(data), MIN(data)) + 1 - COUNT(*) FROM dim_data));
CALL assert_igual('calendario cobre todas as OS', '0',
                  (SELECT COUNT(*) FROM oficina.ordens_servico os
                    WHERE NOT EXISTS (SELECT 1 FROM dim_data d WHERE d.data = DATE(os.aberta_em))));
CALL assert_igual('chave de data no formato AAAAMMDD', '20261225',
                  (SELECT data_key FROM dim_data WHERE data = '2026-12-25'));
CALL assert_igual('Natal e feriado e nao e dia util', 'Natal|0',
                  (SELECT CONCAT(feriado, '|', dia_util) FROM dim_data WHERE data = '2026-12-25'));
CALL assert_igual('sabado e fim de semana', 'sabado|1|0',
                  (SELECT CONCAT(nome_dia, '|', fim_de_semana, '|', dia_util) FROM dim_data WHERE data = '2026-12-26'));
CALL assert_igual('2026 tem 12 fins de mes', '12',
                  (SELECT COUNT(*) FROM dim_data WHERE ano = 2026 AND fim_do_mes));
CALL assert_erro('calendario com intervalo invertido e recusado',
                 'CALL sp_gerar_calendario(''2026-02-01'', ''2026-01-01'')', 'invalido');

-- ---------- Snapshot de estoque ----------
CALL assert_igual('saldo do mes atual bate com o estoque de todas as pecas', '0',
                  (SELECT COUNT(*) FROM fato_estoque_mensal f
                     JOIN dim_data d ON d.data_key = f.mes_key
                     JOIN oficina.pecas p ON p.id = f.peca_id
                    WHERE d.data = LAST_DAY(CURRENT_DATE) AND f.saldo_fim <> p.estoque));
CALL assert_igual('snapshot reconcilia com o saldo reconstruido na origem', '0',
                  (SELECT COUNT(*) FROM oficina.vw_estoque_mensal e
                     JOIN oficina.pecas p ON p.codigo = e.codigo
                     JOIN dim_data d ON d.ano_mes = e.mes AND d.fim_do_mes
                     JOIN fato_estoque_mensal f ON f.mes_key = d.data_key AND f.peca_id = p.id
                    WHERE f.saldo_fim <> e.saldo_fim_mes));
CALL assert_igual('toda peca tem saldo em todos os meses do snapshot', '0',
                  (SELECT COUNT(DISTINCT mes_key) * (SELECT COUNT(*) FROM oficina.pecas) - COUNT(*)
                     FROM fato_estoque_mensal));
CALL assert_igual('valor do estoque = saldo x preco de lista', '0',
                  (SELECT COUNT(*) FROM fato_estoque_mensal f
                     JOIN dim_item d ON d.item_key = f.item_key
                    WHERE f.valor_estoque <> f.saldo_fim * d.preco_lista));
CALL assert_igual('nenhum saldo negativo no historico', '0',
                  (SELECT COUNT(*) FROM fato_estoque_mensal WHERE saldo_fim < 0));

-- ---------- Portão de qualidade ----------
-- Uma linha estranha no fato faz a carga não reconciliar: a carga falha,
-- desfaz o que fez e deixa o erro registrado
INSERT INTO fato_itens_os
SELECT 999999, tipo_item, item_id, data_key, cliente_key, veiculo_key, mecanico_key, item_key,
       1, 1.00, 1.00, NOW(6)
  FROM fato_itens_os LIMIT 1;
CALL assert_erro('carga que nao reconcilia e recusada', 'CALL sp_carregar_dw()', 'nao reconcilia');
CALL assert_igual('falha fica registrada no log da carga', 'erro',
                  (SELECT status FROM etl_execucoes ORDER BY id DESC LIMIT 1));
CALL assert_igual('log guarda a mensagem do erro', '1',
                  (SELECT mensagem LIKE '%nao reconcilia%' FROM etl_execucoes ORDER BY id DESC LIMIT 1));
CALL assert_igual('carga recusada nao deixa transacao aberta', '0', @@in_transaction);
DELETE FROM fato_itens_os WHERE os_id = 999999;
CALL sp_carregar_dw();
CALL assert_igual('carga volta a passar depois da correcao', 'sucesso',
                  (SELECT status FROM etl_execucoes ORDER BY id DESC LIMIT 1));

DROP PROCEDURE assert_igual;
DROP PROCEDURE assert_erro;

SELECT CONCAT('Todos os ', @testes, ' testes do DW passaram') AS resultado;
