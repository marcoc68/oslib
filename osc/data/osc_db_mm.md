# `osc_db_mm`

Classe MQL5 de persistência SQLite, implementada em [`osc_db_mm.mqh`](osc_db_mm.mqh) e derivada de `osc_db`. O EA `ose-p8-002-000-mm` usa a classe de integração [`osc_db_mm_p8_002_000`](osc_db_mm_p8_002_000.mqh), que deriva desta classe e coordena as gravações específicas do EA; sua API está documentada em [`osc_db_mm_p8_002_000.md`](osc_db_mm_p8_002_000.md).

## Migração e sessões

- `OpenSession()` abre a base comum e cria a estrutura necessária. As alterações são aditivas: colunas novas são adicionadas às tabelas existentes; linhas anteriores não são removidas nem reescritas.
- Colunas novas em sessões/deals antigos permanecem `NULL`; não são reconstruídas nem preenchidas retroativamente.
- Cada sessão recebe um `session_id` próprio e registra conta/servidor, símbolo, magic, parâmetros, moeda, `TARIFA`, atraso configurado do ambiente de teste, penalidade de fila e unidade, versão do EA, especificações do símbolo e configuração dos indicadores.
- A base é compartilhada por instâncias da mesma conta e prefixo (`ose_mm_<login>_<prefixo>.sqlite`; prefixo configurável no EA ou os três primeiros caracteres do símbolo); `busy_timeout=1000` aguarda bloqueios transitórios. O SQLite serializa escritores no arquivo, portanto o timeout não garante que bloqueios prolongados sejam evitados.

## Tabelas

| Tabela | Finalidade |
|---|---|
| `mm_sessions` | Configuração e duração de cada execução, incluindo atraso do ambiente de teste e timestamps do servidor, local e monotônico. |
| `mm_samples` | Book, sinais, posição, preços calculados, volatilidade em janelas curtas e indicadores de tendência. |
| `mm_deals` | Execuções do símbolo, valores de comissão e `fee` da corretora, custos manuais separados e referência/idade da amostra associada. |
| `mm_order_events` | Solicitações e respostas de ordens, mudanças de estado, cancelamentos e fills, com retcodes, motivos, correlação da amostra e níveis do book. |
| `mm_health` | Contadores de atividade, motivos de não cotação, falhas de ordem e saúde da persistência, gravados periodicamente. |

Os níveis do book nos eventos usam `preço:volume|preço:volume|...`; são limitados aos três melhores preços de cada lado e não representam posição na fila. `signal_sample_id` aponta para a amostra bem-sucedida mais recente e `signal_age_ms` permite identificar contexto antigo; não é uma reconstrução histórica exata do instante do fill.

## Sinais gravados

- `volatility_1s`, `volatility_5s`, `volatility_30s`: soma de `|Δmid|` dentro de cada janela, em pontos de preço. O contador de observações refere-se à janela de 30 s.
- `atr_m1`: ATR(14) M1; `ema_m1`: EMA(20) M1; `ema_slope_m1`: diferença entre a EMA do candle fechado mais recente e a EMA de três candles fechados antes.
- `trend_direction`: `1` para inclinação positiva, `-1` para negativa e `0` para plana. Campos de indicador ficam `NULL` quando o handle ou os dados ainda não estão disponíveis.
- Esses sinais são apenas observacionais: não participam da decisão de cotação.

## Premissas de custos

`TARIFA` e `InpPedagioFila` são valores separados. `TARIFA` é a tarifa adicional por ida e volta e participa do cálculo do resultado diário; o pedágio de fila é uma premissa por contrato e não é subtraído do resultado nem altera as ordens. Em `mm_deals`, `commission` e `fee` contêm somente os valores reportados pela corretora. Os valores manuais são gravados separadamente em `tarifa_manual` e `pedagio`, respectivamente, como débitos (negativos), rateados pela metade do custo de ida e volta por volume em cada deal de compra/venda; outros tipos de deal recebem zero. As colunas ficam `NULL` nos registros antigos, sem recálculo retroativo. Novas sessões gravam `queue_penalty_unit=1`; sessões antigas preservam o valor já registrado. Os valores usam a moeda registrada da conta; configure os inputs antes de habilitar a gravação.

## Saúde e limites

`mm_health` é atualizado em intervalos de aproximadamente um segundo e também no encerramento normal. Os contadores de ciclos/motivos são zerados após uma gravação bem-sucedida; contadores de escritas e falhas SQLite são acumulados na memória durante a sessão. Uma queda abrupta do terminal pode impedir a gravação do último intervalo e o fechamento da sessão.

As gravações SQLite são síncronas e cada amostra/evento é persistido individualmente. As novas tabelas aumentam o volume de escrita; o book completo não é gravado em cada amostra, apenas os três melhores níveis nos eventos de ordem/fill.