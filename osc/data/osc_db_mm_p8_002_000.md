# `osc_db_mm_p8_002_000`

Classe de persistência SQLite específica para o EA `ose-p8-002-000-mm`. Implementada em [`osc_db_mm_p8_002_000.mqh`](osc_db_mm_p8_002_000.mqh), deriva de [`osc_db_mm`](osc_db_mm.mqh), que mantém a criação do esquema, migrações e comandos SQL.

## Responsabilidades

- Abrir a sessão, montar o nome `ose_mm_<login>_<prefixo>.sqlite` e preencher os metadados da conta, símbolo, parâmetros (incluindo `InpPedagioAmbienteTesteMs`) e especificações do contrato.
- Registrar amostras e sinais, eventos de ordem, deals e dados de saúde; correlacionar eventos e fills à amostra mais recente bem-sucedida. `RegistrarTransacaoOrdem()` classifica respostas e mudanças de estado das ordens do símbolo/magic da sessão e retorna `1` quando encontra um evento correspondente, ou `0` caso contrário.
- Serializar os três melhores níveis de bid/ask para eventos de ordem e fill. Os snapshots não indicam posição na fila.
- Fazer a descarga final de saúde e fechar a sessão.

A classe não altera regras de cotação nem calcula os sinais. O EA fornece os valores calculados em `osc_db_mm_p8_002_000_sample` e os parâmetros da sessão em `osc_db_mm_p8_002_000_session_parameters`.

## Uso

O EA chama `DatabasePrefixValid()` durante a validação dos parâmetros, `OpenP8Session()` quando `InpGravarSessaoBanco=true`, e encaminha amostras, transações de ordens, deals e dados de saúde aos métodos correspondentes. `RegistrarTransacaoOrdem()` retorna antes de consultar ordens quando não há sessão aberta; o EA usa o retorno para atualizar o contador de saúde. `UpdateBookContext()` atualiza o snapshot associado a eventos subsequentes. `CloseP8Session()` grava a última linha de saúde e encerra a sessão.

`InsertSelectedDeal()` requer que o chamador já tenha selecionado o ticket com `HistoryDealSelect`; não seleciona novamente o deal. A chamada é feita apenas para deals adicionados, depois da seleção no `OnTradeTransaction`. Deals de outros símbolos são ignorados. Comissão e `fee` são gravadas como retornadas pela corretora; `tarifa_manual` é rateada entre deals de compra/venda, e `pedagio` é rateado apenas para deals do magic da sessão.

Quando a sessão não está aberta, os métodos de gravação retornam sem chamar as operações de banco. `WriteHealth()` retorna `1` quando grava, `0` quando não há sessão ou o intervalo mínimo ainda não venceu, e `-1` se a gravação falha.

Consulte [`osc_db_mm.md`](osc_db_mm.md) para esquema, campos e premissas de custos, e [`../../ose/ose-p8-002-000-mm.md`](../../ose/ose-p8-002-000-mm.md) para o comportamento do EA.
