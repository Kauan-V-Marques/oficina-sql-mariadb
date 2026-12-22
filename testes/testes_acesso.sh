#!/usr/bin/env bash
# =============================================================
# Testes do controle de acesso (sql/09_seguranca.sql)
#
# Cria um usuário temporário para cada papel, conecta com ele e
# verifica o que o papel pode e o que NÃO pode fazer. Os usuários
# são removidos no final, mesmo se um teste falhar.
#
#   DB_CLIENT     cliente sem usuário (padrão: mariadb)
#                 ex.: "docker exec -i oficina-mariadb mariadb"
#   DB_ROOT_ARGS  credenciais de administrador (padrão: -uroot)
# =============================================================
set -uo pipefail

CLIENT=${DB_CLIENT:-mariadb}
ROOT_ARGS=${DB_ROOT_ARGS:--uroot}
SENHA="Teste-$RANDOM$RANDOM"
PAPEIS=(atendente gestor analista_bi etl_dw)
testes=0

# Credenciais passam por variáveis, nunca pelo histórico do shell
root() { $CLIENT $ROOT_ARGS -N "$@"; }
como() { local papel=$1; shift; $CLIENT -u"t_$papel" -p"$SENHA" -N "$@"; }

limpar() {
    for papel in "${PAPEIS[@]}"; do
        root -e "DROP USER IF EXISTS 't_$papel'@'localhost'" 2>/dev/null
    done
}
trap limpar EXIT

falhou() { echo "FALHOU: $1"; exit 1; }

# permite <descricao> <papel> <sql>: o comando precisa funcionar
permite() {
    local saida
    if ! saida=$(como "$2" -e "$3" 2>&1); then
        falhou "$1 (erro: $saida)"
    fi
    testes=$((testes + 1))
    echo "ok  $1"
}

# nega <descricao> <papel> <sql> <trecho>: precisa falhar com o trecho na mensagem
nega() {
    local saida
    if saida=$(como "$2" -e "$3" 2>&1); then
        falhou "$1 (o comando deveria ter falhado)"
    fi
    if [[ $saida != *"$4"* ]]; then
        falhou "$1 (erro inesperado: $saida)"
    fi
    testes=$((testes + 1))
    echo "ok  $1"
}

# confere <descricao> <esperado> <sql como administrador>
confere() {
    local obtido
    obtido=$(root -e "$3" 2>&1) || falhou "$1 (erro: $obtido)"
    [[ $obtido == "$2" ]] || falhou "$1 (esperado $2, obtido $obtido)"
    testes=$((testes + 1))
    echo "ok  $1"
}

limpar
for papel in "${PAPEIS[@]}"; do
    root -e "CREATE USER 't_$papel'@'localhost' IDENTIFIED BY '$SENHA';
             GRANT $papel TO 't_$papel'@'localhost';
             SET DEFAULT ROLE $papel FOR 't_$papel'@'localhost';" || falhou "criar usuario do papel $papel"
done

NEGADO="denied"

# ---------- atendente ----------
permite "atendente consulta a fila do balcao" atendente \
    "SELECT COUNT(*) FROM oficina.vw_ordens_em_aberto"
permite "atendente atende um cliente do inicio ao fim pelas procedures" atendente \
    "CALL oficina.sp_abrir_os('GHM4B52', 1, 99999, 'teste de acesso', @os);
     CALL oficina.sp_adicionar_servico(@os, 1, 1);
     CALL oficina.sp_adicionar_peca(@os, 1, 1);
     CALL oficina.sp_concluir_os(@os);"
permite "atendente atualiza o telefone do cliente" atendente \
    "UPDATE oficina.clientes SET telefone = '(15) 97777-0002' WHERE id = 2"
nega "atendente nao altera o CPF (permissao por coluna)" atendente \
    "UPDATE oficina.clientes SET cpf = '00000000000' WHERE id = 2" "$NEGADO"
nega "atendente nao escreve direto na OS" atendente \
    "UPDATE oficina.ordens_servico SET km_entrada = 1 WHERE id = 1" "$NEGADO"
nega "atendente nao lanca item sem passar pela procedure" atendente \
    "INSERT INTO oficina.os_pecas (os_id, peca_id, quantidade, preco_unitario) VALUES (1, 1, 1, 0.01)" "$NEGADO"
nega "atendente nao muda preco" atendente \
    "UPDATE oficina.pecas SET preco = 1 WHERE id = 1" "$NEGADO"
nega "atendente nao exclui clientes" atendente \
    "DELETE FROM oficina.clientes WHERE id = 9" "$NEGADO"
nega "atendente nao faz fechamento mensal" atendente \
    "CALL oficina.sp_fechar_mes('2026-10')" "$NEGADO"
nega "atendente nao le o data mart" atendente \
    "SELECT COUNT(*) FROM oficina_dw.fato_itens_os" "$NEGADO"
nega "atendente nao le o razao de estoque" atendente \
    "SELECT COUNT(*) FROM oficina.movimentacoes_estoque" "$NEGADO"

# ---------- gestor ----------
permite "gestor consulta a operacao e o data mart" gestor \
    "SELECT COUNT(*) FROM oficina.ordens_servico; SELECT COUNT(*) FROM oficina_dw.fato_ordens"
permite "gestor reajusta o preco de um servico" gestor \
    "UPDATE oficina.servicos SET preco = preco + 10 WHERE id = 2;
     UPDATE oficina.servicos SET preco = preco - 10 WHERE id = 2;"
permite "gestor registra compra de pecas" gestor \
    "CALL oficina.sp_entrada_estoque(3, 4)"
permite "gestor dispara a carga do data mart" gestor \
    "CALL oficina_dw.sp_carregar_dw()"
nega "gestor chega ao fechamento, que e recusado pela regra e nao pela permissao" gestor \
    "CALL oficina.sp_fechar_mes('2026-10')" "em aberto"
nega "gestor nao renomeia servico" gestor \
    "UPDATE oficina.servicos SET descricao = 'X' WHERE id = 2" "$NEGADO"
nega "gestor nao altera estoque sem movimentacao" gestor \
    "UPDATE oficina.pecas SET estoque = 999 WHERE id = 1" "$NEGADO"
nega "gestor nao apaga o razao de estoque" gestor \
    "DELETE FROM oficina.movimentacoes_estoque" "$NEGADO"
nega "gestor nao apaga a auditoria" gestor \
    "DELETE FROM oficina.auditoria" "$NEGADO"

# ---------- analista_bi ----------
permite "analista le o modelo estrela" analista_bi \
    "SELECT SUM(f.valor) FROM oficina_dw.fato_itens_os f JOIN oficina_dw.dim_data d ON d.data_key = f.data_key"
permite "analista le os fechamentos oficiais" analista_bi \
    "SELECT COUNT(*) FROM oficina.vw_fechamentos"
nega "analista nao ve CPF na base operacional" analista_bi \
    "SELECT cpf FROM oficina.clientes" "$NEGADO"
nega "analista nao le a view analitica da operacao" analista_bi \
    "SELECT COUNT(*) FROM oficina.vw_fato_itens_os" "$NEGADO"
nega "analista nao escreve no data mart" analista_bi \
    "DELETE FROM oficina_dw.fato_itens_os" "$NEGADO"
nega "analista nao roda a carga" analista_bi \
    "CALL oficina_dw.sp_carregar_dw()" "$NEGADO"
nega "analista nao le o staging" analista_bi \
    "SELECT COUNT(*) FROM oficina_dw.stg_itens" "$NEGADO"

# ---------- etl_dw ----------
permite "conta de ETL roda a carga" etl_dw \
    "CALL oficina_dw.sp_carregar_dw()"
nega "conta de ETL nao le os fatos" etl_dw \
    "SELECT COUNT(*) FROM oficina_dw.fato_itens_os" "$NEGADO"
nega "conta de ETL nao le clientes" etl_dw \
    "SELECT COUNT(*) FROM oficina.clientes" "$NEGADO"

# ---------- Rastros deixados pelos papéis ----------
confere "auditoria registra o gestor como autor do reajuste" "2" \
    "SELECT COUNT(*) FROM oficina.auditoria WHERE tabela = 'servicos' AND usuario = 't_gestor@localhost'"
confere "auditoria registra o atendente na troca de telefone" "1" \
    "SELECT COUNT(*) FROM oficina.auditoria WHERE tabela = 'clientes' AND usuario = 't_atendente@localhost'"
confere "historico de status registra o atendente" "aberta>em_andamento>concluida" \
    "SELECT GROUP_CONCAT(h.status_novo ORDER BY h.id SEPARATOR '>')
       FROM oficina.os_status_historico h
      WHERE h.usuario = 't_atendente@localhost'"
confere "cargas disparadas pelos papeis terminaram com sucesso" "0" \
    "SELECT COUNT(*) FROM (SELECT status FROM oficina_dw.etl_execucoes ORDER BY id DESC LIMIT 2) t
      WHERE status <> 'sucesso'"
confere "carga reconcilia depois do atendimento feito pelo atendente" "0.00" \
    "SELECT oficina_dw.fn_diferenca_receita()"

echo "Todos os $testes testes de acesso passaram"
