-- =============================================================
-- Controle de acesso por papéis (RBAC)
--
--   atendente    balcão: cadastra clientes e veículos e opera OS
--                apenas pelas procedures (que validam as regras)
--   gestor       consulta tudo, reajusta preços, compra peças e
--                faz o fechamento mensal
--   analista_bi  lê somente o data mart (sem CPF, sem tabelas da
--                operação)
--   etl_dw       executa a carga do data mart e nada mais
--
-- Os usuários reais recebem um papel com GRANT <papel> TO <usuário>
-- e SET DEFAULT ROLE; nenhuma senha fica no repositório.
-- As procedures são SQL SECURITY DEFINER: quem pode executá-las não
-- precisa (nem deve ter) escrita direta nas tabelas.
-- =============================================================

DROP ROLE IF EXISTS atendente;
DROP ROLE IF EXISTS gestor;
DROP ROLE IF EXISTS analista_bi;
DROP ROLE IF EXISTS etl_dw;

CREATE ROLE atendente;
CREATE ROLE gestor;
CREATE ROLE analista_bi;
CREATE ROLE etl_dw;

-- ---------- atendente ----------
GRANT SELECT ON oficina.clientes             TO atendente;
GRANT SELECT ON oficina.veiculos             TO atendente;
GRANT SELECT ON oficina.mecanicos            TO atendente;
GRANT SELECT ON oficina.servicos             TO atendente;
GRANT SELECT ON oficina.pecas                TO atendente;
GRANT SELECT ON oficina.vw_ordens_detalhadas TO atendente;
GRANT SELECT ON oficina.vw_ordens_em_aberto  TO atendente;
GRANT SELECT ON oficina.vw_historico_veiculos TO atendente;
GRANT INSERT ON oficina.clientes             TO atendente;
GRANT INSERT ON oficina.veiculos             TO atendente;
-- Só os dados de contato; CPF e data de cadastro não mudam pelo balcão
GRANT UPDATE (nome, telefone, email) ON oficina.clientes TO atendente;
GRANT EXECUTE ON PROCEDURE oficina.sp_abrir_os          TO atendente;
GRANT EXECUTE ON PROCEDURE oficina.sp_adicionar_servico TO atendente;
GRANT EXECUTE ON PROCEDURE oficina.sp_remover_servico   TO atendente;
GRANT EXECUTE ON PROCEDURE oficina.sp_adicionar_peca    TO atendente;
GRANT EXECUTE ON PROCEDURE oficina.sp_remover_peca      TO atendente;
GRANT EXECUTE ON PROCEDURE oficina.sp_concluir_os       TO atendente;
GRANT EXECUTE ON PROCEDURE oficina.sp_cancelar_os       TO atendente;

-- ---------- gestor ----------
GRANT SELECT ON oficina.*    TO gestor;
GRANT SELECT ON oficina_dw.* TO gestor;
GRANT UPDATE (preco, estoque_minimo) ON oficina.pecas TO gestor;
GRANT UPDATE (preco)                 ON oficina.servicos TO gestor;
GRANT UPDATE (ativo, especialidade)  ON oficina.mecanicos TO gestor;
GRANT EXECUTE ON PROCEDURE oficina.sp_entrada_estoque TO gestor;
GRANT EXECUTE ON PROCEDURE oficina.sp_fechar_mes      TO gestor;
GRANT EXECUTE ON PROCEDURE oficina.sp_reabrir_mes     TO gestor;
GRANT EXECUTE ON PROCEDURE oficina_dw.sp_carregar_dw  TO gestor;

-- ---------- analista_bi ----------
GRANT SELECT ON oficina_dw.dim_data            TO analista_bi;
GRANT SELECT ON oficina_dw.dim_cliente         TO analista_bi;
GRANT SELECT ON oficina_dw.dim_veiculo         TO analista_bi;
GRANT SELECT ON oficina_dw.dim_mecanico        TO analista_bi;
GRANT SELECT ON oficina_dw.dim_item            TO analista_bi;
GRANT SELECT ON oficina_dw.fato_itens_os       TO analista_bi;
GRANT SELECT ON oficina_dw.fato_ordens         TO analista_bi;
GRANT SELECT ON oficina_dw.fato_estoque_mensal TO analista_bi;
GRANT SELECT ON oficina_dw.etl_execucoes       TO analista_bi;
-- Os fechamentos são números oficiais do mês, sem dado pessoal
GRANT SELECT ON oficina.vw_fechamentos         TO analista_bi;

-- ---------- etl_dw ----------
GRANT EXECUTE ON PROCEDURE oficina_dw.sp_carregar_dw TO etl_dw;
GRANT SELECT ON oficina_dw.etl_execucoes TO etl_dw;
