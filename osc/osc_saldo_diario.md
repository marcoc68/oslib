# `osc_saldo_diario`

Classe reutilizável de `Include/oslib/osc/osc_saldo_diario.mqh` para acumular os deals do dia de um símbolo, manter o saldo líquido e calcular o resultado realizado para esse símbolo e magic.

## Uso básico

1. Chame `Configurar(simbolo, magic, tarifa, pedagioPorContrato)`.
2. Chame `CarregarInicial()` uma vez para consultar o histórico desde a meia-noite do servidor.
3. Encaminhe inclusões e alterações de deals para `AtualizarDealSelecionado(ticket)` depois de selecionar o ticket com `HistoryDealSelect`; encaminhe exclusões para `RemoverDeal(ticket)`.
4. Chame `AtualizarDia()` periodicamente para limpar os acumulados na virada do dia sem reler o histórico.

## Acumulados e estado

- `QuantidadeDeals()` conta deals de compra e venda do símbolo configurado.
- `quantidadeContratos()` soma metade do volume de cada deal de compra e venda, representando o volume de ida e volta.
- `Tarifas()`, `Pedagios()` e `SaldoLiquido()` resumem somente o símbolo configurado. `SaldoLiquido()` considera lucro, swap, comissão, tarifa do servidor e a parcela configurada de `tarifa`; `Pedagios()` acumula separadamente, apenas para deals do magic configurado, a penalidade estimada por contrato, alocada pela metade em cada deal de compra/venda.
- `ResultadoEa()` considera o símbolo e o magic configurados; inclui os custos adicionais e do servidor nos deals de compra/venda.
- `resumoIndisponivel()` identifica falha de carga ou manutenção do cache. `resumoIncompleto()` identifica falha de consulta em evento; esse estado não bloqueia a negociação por si só. `Estado()` mantém os códigos numéricos legados, e `Aviso()` retorna a mensagem associada.

## Cache por ticket

Os dados dos deals ficam em um array compacto e um `CHashMap<ulong,int>` indexa o ticket para seu índice. A busca é O(1) em média; ao remover um item, o último elemento ocupa sua posição e o índice é atualizado, evitando deslocar os elementos restantes. A carga inicial e a virada do dia limpam e reconstroem o índice junto com o array.

O cache só acompanha eventos recebidos enquanto o terminal está ativo. Se houver desconexão ou perda de eventos, reinicialize a classe/EA para reconciliar os totais com o histórico.