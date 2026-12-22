-- =============================================================
-- Testes automatizados das regras de negócio
-- Rodar depois de criar o banco: qualquer falha interrompe o script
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

-- Executa um comando que DEVE falhar com uma mensagem contendo p_trecho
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

-- ---------- Preparação ----------
INSERT INTO clientes (nome, cpf) VALUES ('Cliente de Teste', '99999999999');
SET @cliente = LAST_INSERT_ID();
INSERT INTO veiculos (cliente_id, placa, marca, modelo, ano) VALUES (@cliente, 'TST1A23', 'Teste', 'Modelo', 2020);
INSERT INTO pecas (codigo, descricao, preco, estoque, estoque_minimo) VALUES ('TESTE-01', 'Peca de teste', 100.00, 5, 1);
SET @peca = LAST_INSERT_ID();
SET @troca_oleo = (SELECT id FROM servicos WHERE descricao = 'Troca de oleo e filtro');

-- ---------- Abertura de OS ----------
CALL sp_abrir_os('tst-1a23', 1, 1000, 'teste automatizado', @os);
CALL assert_igual('abre OS com placa em minusculas e com hifen', 'aberta',
                  (SELECT status FROM ordens_servico WHERE id = @os));

CALL assert_erro('nao abre segunda OS para o mesmo veiculo',
                 'CALL sp_abrir_os(''TST1A23'', 1, 1500, NULL, @x)', 'ja possui ordem');
CALL assert_erro('nao abre OS com mecanico inativo',
                 'CALL sp_abrir_os(''TST1A23'', 5, 1500, NULL, @x)', 'inativo');
CALL assert_erro('nao abre OS com mecanico inexistente',
                 'CALL sp_abrir_os(''TST1A23'', 999999, 1500, NULL, @x)', 'inexistente');
CALL assert_erro('nao abre OS para placa inexistente',
                 'CALL sp_abrir_os(''ZZZ9Z99'', 1, 1500, NULL, @x)', 'nao cadastrado');
CALL assert_erro('nao abre OS sem quilometragem',
                 'CALL sp_abrir_os(''TST1A23'', 1, NULL, NULL, @x)', 'obrigatoria');
CALL assert_igual('OS recusada nao deixa transacao aberta', '0', @@in_transaction);
CALL assert_erro('nao lanca servico em OS inexistente',
                 'CALL sp_adicionar_servico(999999, 1, 1)', 'nao encontrada');
CALL assert_erro('nao lanca servico inexistente',
                 'CALL sp_adicionar_servico(@os, 999999, 1)', 'Servico nao encontrado');
CALL assert_erro('nao lanca peca inexistente',
                 'CALL sp_adicionar_peca(@os, 999999, 1)', 'Peca nao encontrada');

-- ---------- Peças e estoque ----------
CALL sp_adicionar_peca(@os, @peca, 2);
CALL assert_igual('peca usada sai do estoque', '3', (SELECT estoque FROM pecas WHERE id = @peca));
CALL assert_igual('primeiro item coloca a OS em andamento', 'em_andamento',
                  (SELECT status FROM ordens_servico WHERE id = @os));
CALL assert_igual('valor das pecas e calculado', '200.00',
                  (SELECT valor_pecas FROM ordens_servico WHERE id = @os));
CALL assert_igual('saida fica registrada no historico', '2',
                  (SELECT quantidade FROM movimentacoes_estoque
                    WHERE peca_id = @peca AND os_id = @os AND tipo = 'saida'));

CALL sp_adicionar_peca(@os, @peca, 1);
CALL assert_igual('adicionar a mesma peca soma a quantidade', '3',
                  (SELECT quantidade FROM os_pecas WHERE os_id = @os AND peca_id = @peca));
CALL assert_igual('estoque acompanha a soma', '2', (SELECT estoque FROM pecas WHERE id = @peca));

CALL assert_erro('bloqueia peca sem estoque suficiente',
                 'CALL sp_adicionar_peca(@os, @peca, 10)', 'Estoque insuficiente');
CALL assert_igual('estoque nao muda quando a peca e recusada', '2',
                  (SELECT estoque FROM pecas WHERE id = @peca));

CALL assert_erro('quantidade zero de peca e recusada',
                 'CALL sp_adicionar_peca(@os, @peca, 0)', 'deve ser positiva');
CALL assert_erro('quantidade nula de peca e recusada',
                 'CALL sp_adicionar_peca(@os, @peca, NULL)', 'deve ser positiva');
CALL assert_igual('quantidade invalida nao altera o item', '3',
                  (SELECT quantidade FROM os_pecas WHERE os_id = @os AND peca_id = @peca));

-- Alteração direta da quantidade (sem procedure) também mexe no estoque
UPDATE os_pecas SET quantidade = 1 WHERE os_id = @os AND peca_id = @peca;
CALL assert_igual('reduzir a quantidade devolve a diferenca ao estoque', '4',
                  (SELECT estoque FROM pecas WHERE id = @peca));
CALL assert_igual('devolucao parcial fica registrada como entrada', '2',
                  (SELECT quantidade FROM movimentacoes_estoque
                    WHERE peca_id = @peca AND os_id = @os AND tipo = 'entrada'));
CALL assert_erro('aumentar a quantidade acima do estoque e recusado',
                 'UPDATE os_pecas SET quantidade = 9 WHERE os_id = @os AND peca_id = @peca', 'Estoque insuficiente');
UPDATE os_pecas SET quantidade = 3 WHERE os_id = @os AND peca_id = @peca;
CALL assert_igual('aumentar a quantidade baixa a diferenca do estoque', '2',
                  (SELECT estoque FROM pecas WHERE id = @peca));
CALL assert_erro('trocar a peca de um item e recusado',
                 'UPDATE os_pecas SET peca_id = 1 WHERE os_id = @os AND peca_id = @peca', 'Remova o item');

CALL sp_remover_peca(@os, @peca);
CALL assert_igual('remover a peca devolve ao estoque', '5', (SELECT estoque FROM pecas WHERE id = @peca));
CALL assert_igual('valor das pecas volta a zero', '0.00',
                  (SELECT valor_pecas FROM ordens_servico WHERE id = @os));

-- ---------- Conclusão ----------
CALL assert_erro('nao conclui OS sem servicos', 'CALL sp_concluir_os(@os)', 'sem servicos');

CALL sp_adicionar_servico(@os, @troca_oleo, 1);
CALL sp_adicionar_peca(@os, @peca, 1);
CALL assert_igual('total = servicos + pecas', '190.00',
                  (SELECT valor_total FROM ordens_servico WHERE id = @os));

CALL assert_erro('quantidade zero de servico e recusada',
                 'CALL sp_adicionar_servico(@os, @troca_oleo, 0)', 'deve ser positiva');
CALL assert_erro('nao remove peca que nao esta na OS',
                 'CALL sp_remover_peca(@os, 999999)', 'nao faz parte');

-- Serviço lançado por engano é removido e o total recalculado
SET @alinhamento = (SELECT id FROM servicos WHERE descricao = 'Alinhamento e balanceamento');
CALL sp_adicionar_servico(@os, @alinhamento, 2);
CALL assert_igual('servico com quantidade 2 soma ao total', '430.00',
                  (SELECT valor_total FROM ordens_servico WHERE id = @os));
CALL sp_remover_servico(@os, @alinhamento);
CALL assert_igual('remover servico recalcula o total', '190.00',
                  (SELECT valor_total FROM ordens_servico WHERE id = @os));
CALL assert_erro('nao remove servico que nao esta na OS',
                 'CALL sp_remover_servico(@os, @alinhamento)', 'nao faz parte');

-- O item guarda o preço do dia: reajuste no catálogo não muda OS já lançada
UPDATE servicos SET preco = preco + 50 WHERE id = @troca_oleo;
CALL assert_igual('reajuste do catalogo nao altera OS existente', '190.00',
                  (SELECT valor_total FROM ordens_servico WHERE id = @os));
UPDATE servicos SET preco = preco - 50 WHERE id = @troca_oleo;

CALL assert_erro('data de conclusao em OS nao concluida e recusada',
                 'UPDATE ordens_servico SET concluida_em = NOW() WHERE id = @os', 'ck_os_conclusao');

CALL sp_concluir_os(@os);
CALL assert_igual('OS concluida', 'concluida', (SELECT status FROM ordens_servico WHERE id = @os));
CALL assert_igual('data de conclusao preenchida automaticamente', '1',
                  (SELECT concluida_em IS NOT NULL FROM ordens_servico WHERE id = @os));

CALL assert_erro('OS concluida nao aceita novos itens',
                 'CALL sp_adicionar_peca(@os, @peca, 1)', 'nao pode ser alterada');
CALL assert_erro('OS concluida nao volta a ficar aberta',
                 'UPDATE ordens_servico SET status = ''aberta'' WHERE id = @os', 'nao pode mudar de status');
CALL assert_erro('OS concluida nao tem a quilometragem alterada',
                 'UPDATE ordens_servico SET km_entrada = 5000 WHERE id = @os', 'nao pode ser alterada');
CALL assert_erro('OS concluida nao troca de mecanico',
                 'UPDATE ordens_servico SET mecanico_id = 2 WHERE id = @os', 'nao pode ser alterada');
CALL assert_erro('OS concluida nao tem a data de conclusao apagada',
                 'UPDATE ordens_servico SET concluida_em = NULL WHERE id = @os', 'nao pode ser alterada');
CALL assert_erro('OS concluida nao perde servicos',
                 'CALL sp_remover_servico(@os, @troca_oleo)', 'nao pode ser alterada');
CALL assert_erro('OS concluida nao pode ser cancelada',
                 'CALL sp_cancelar_os(@os)', 'nao pode ser alterada');
CALL assert_erro('OS nao pode ser excluida',
                 'DELETE FROM ordens_servico WHERE id = @os', 'nao sao excluidas');
CALL assert_erro('quilometragem nao pode ser menor que a da ultima visita',
                 'CALL sp_abrir_os(''TST1A23'', 1, 900, NULL, @x)', 'Quilometragem menor');

-- ---------- Cancelamento ----------
CALL sp_abrir_os('TST1A23', 2, 2000, NULL, @os2);
CALL sp_adicionar_peca(@os2, @peca, 2);
CALL assert_igual('estoque antes do cancelamento', '2', (SELECT estoque FROM pecas WHERE id = @peca));
CALL sp_cancelar_os(@os2);
CALL assert_igual('cancelar devolve as pecas ao estoque', '4', (SELECT estoque FROM pecas WHERE id = @peca));
CALL assert_igual('OS fica cancelada', 'cancelada', (SELECT status FROM ordens_servico WHERE id = @os2));
CALL assert_igual('OS cancelada fica sem valor', '0.00', (SELECT valor_total FROM ordens_servico WHERE id = @os2));
CALL assert_igual('OS cancelada nao tem data de conclusao', '1',
                  (SELECT concluida_em IS NULL FROM ordens_servico WHERE id = @os2));
CALL assert_erro('OS cancelada nao pode ser concluida',
                 'CALL sp_concluir_os(@os2)', 'nao pode ser alterada');
CALL assert_erro('OS cancelada nao aceita peca inserida direto na tabela',
                 'INSERT INTO os_pecas (os_id, peca_id, quantidade, preco_unitario) VALUES (@os2, @peca, 1, 1)',
                 'nao pode ser alterada');
CALL assert_erro('OS cancelada nao pode ser cancelada de novo',
                 'CALL sp_cancelar_os(@os2)', 'nao pode ser alterada');
CALL assert_igual('cancelamento recusado nao deixa transacao aberta', '0', @@in_transaction);

-- ---------- Restrições de dados ----------
CALL assert_erro('placa em formato invalido e recusada',
                 'INSERT INTO veiculos (cliente_id, placa, marca, modelo, ano) VALUES (@cliente, ''AB12345'', ''X'', ''Y'', 2020)',
                 'ck_veiculos_placa');
CALL assert_erro('CPF com letras e recusado',
                 'INSERT INTO clientes (nome, cpf) VALUES (''X'', ''1234567890A'')', 'ck_clientes_cpf');
CALL assert_erro('CPF repetido e recusado',
                 'INSERT INTO clientes (nome, cpf) VALUES (''X'', ''99999999999'')', 'uq_clientes_cpf');
CALL assert_erro('e-mail sem dominio e recusado',
                 'INSERT INTO clientes (nome, cpf, email) VALUES (''X'', ''88888888888'', ''fulano@'')', 'ck_clientes_email');
CALL assert_erro('placa repetida e recusada',
                 'INSERT INTO veiculos (cliente_id, placa, marca, modelo, ano) VALUES (@cliente, ''TST1A23'', ''X'', ''Y'', 2020)',
                 'uq_veiculos_placa');
CALL assert_erro('ano de fabricacao fora da faixa e recusado',
                 'INSERT INTO veiculos (cliente_id, placa, marca, modelo, ano) VALUES (@cliente, ''TST9Z99'', ''X'', ''Y'', 1900)',
                 'ck_veiculos_ano');
CALL assert_erro('veiculo de cliente inexistente e recusado',
                 'INSERT INTO veiculos (cliente_id, placa, marca, modelo, ano) VALUES (999999, ''TST9Z98'', ''X'', ''Y'', 2020)',
                 'fk_veiculos_cliente');
CALL assert_erro('preco negativo de peca e recusado',
                 'INSERT INTO pecas (codigo, descricao, preco) VALUES (''TESTE-NEG'', ''X'', -1)', 'ck_pecas_preco');
CALL assert_erro('servico com tempo estimado zero e recusado',
                 'INSERT INTO servicos (descricao, preco, tempo_estimado_min) VALUES (''Servico X'', 10, 0)', 'ck_servicos_tempo');
CALL assert_erro('estoque nao pode ficar negativo nem por update direto',
                 'UPDATE pecas SET estoque = -1 WHERE id = @peca', 'ck_pecas_estoque');
CALL assert_erro('entrada de estoque precisa ser positiva',
                 'CALL sp_entrada_estoque(@peca, 0)', 'deve ser positiva');
CALL assert_erro('entrada de estoque de peca inexistente e recusada',
                 'CALL sp_entrada_estoque(999999, 1)', 'Peca nao encontrada');
CALL sp_entrada_estoque(@peca, 6);
CALL assert_igual('entrada de estoque soma ao saldo', '10', (SELECT estoque FROM pecas WHERE id = @peca));
CALL assert_igual('entrada de compra fica no historico sem OS', '6',
                  (SELECT quantidade FROM movimentacoes_estoque
                    WHERE peca_id = @peca AND tipo = 'entrada' AND os_id IS NULL));
CALL assert_igual('historico explica a variacao do saldo desde o cadastro (10 - 5)', '5',
                  (SELECT SUM(IF(tipo = 'entrada', quantidade, -quantidade))
                     FROM movimentacoes_estoque WHERE peca_id = @peca));

-- ---------- Views ----------
CALL assert_igual('view detalhada mostra a OS do teste', 'Cliente de Teste',
                  (SELECT cliente FROM vw_ordens_detalhadas WHERE os_id = @os));
CALL assert_igual('peca de teste nao precisa de reposicao', '0',
                  (SELECT COUNT(*) FROM vw_pecas_para_repor WHERE codigo = 'TESTE-01'));

CALL sp_abrir_os('TST1A23', 2, 3000, NULL, @os3);
CALL assert_igual('OS aberta hoje aparece na fila do balcao com 0 dias', '0',
                  (SELECT dias_em_aberto FROM vw_ordens_em_aberto WHERE os_id = @os3));
CALL assert_igual('OS concluida e cancelada ficam fora da fila do balcao', '0',
                  (SELECT COUNT(*) FROM vw_ordens_em_aberto WHERE os_id IN (@os, @os2)));
CALL sp_cancelar_os(@os3);
CALL assert_igual('OS cancelada sai da fila do balcao', '0',
                  (SELECT COUNT(*) FROM vw_ordens_em_aberto WHERE os_id = @os3));

-- ---------- Camada analítica ----------
CALL assert_igual('fato de itens reconcilia com o faturamento das OS concluidas',
                  (SELECT SUM(valor_total) FROM ordens_servico WHERE status = 'concluida'),
                  (SELECT SUM(valor) FROM vw_fato_itens_os));
CALL assert_igual('fato de itens reconcilia com a view de faturamento mensal',
                  (SELECT SUM(faturamento) FROM vw_faturamento_mensal),
                  (SELECT SUM(valor) FROM vw_fato_itens_os));
CALL assert_igual('fato de itens traz servico e peca da OS de teste', '2',
                  (SELECT COUNT(*) FROM vw_fato_itens_os WHERE os_id = @os));
CALL assert_igual('fato de itens ignora OS cancelada', '0',
                  (SELECT COUNT(*) FROM vw_fato_itens_os WHERE os_id = @os2));
CALL assert_igual('saldo do ultimo mes reconstruido bate com o estoque atual',
                  (SELECT estoque FROM pecas WHERE id = @peca),
                  (SELECT saldo_fim_mes FROM vw_estoque_mensal
                    WHERE codigo = 'TESTE-01' ORDER BY mes DESC LIMIT 1));
CALL assert_igual('cliente de teste aparece no RFM com recencia zero', '0',
                  (SELECT recencia_dias FROM vw_clientes_rfm WHERE cliente_id = @cliente));
CALL assert_igual('todo cliente do RFM recebe um segmento conhecido', '0',
                  (SELECT COUNT(*) FROM vw_clientes_rfm
                    WHERE segmento NOT IN ('fiel', 'regular', 'em risco', 'inativo')));

INSERT INTO pecas (codigo, descricao, preco, estoque, estoque_minimo) VALUES ('TESTE-02', 'Peca sem minimo', 10, 0, 0);
CALL assert_igual('peca zerada sem minimo pede compra de pelo menos 1', '1',
                  (SELECT sugestao_compra FROM vw_pecas_para_repor WHERE codigo = 'TESTE-02'));
CALL assert_igual('sugestao de compra repoe ate o dobro do minimo (2 x 8 - 4)', '12',
                  (SELECT sugestao_compra FROM vw_pecas_para_repor WHERE codigo = 'PNE-175-70'));

DROP PROCEDURE assert_igual;
DROP PROCEDURE assert_erro;

SELECT CONCAT('Todos os ', @testes, ' testes passaram') AS resultado;
